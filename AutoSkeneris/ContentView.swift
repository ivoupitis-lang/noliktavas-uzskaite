import SwiftUI
import AVFoundation
import CoreLocation
import Vision
import PhotosUI
import UIKit

// MARK: - Modelis

struct ScanResult: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var brand: String = "Nezināma marka"
    var model: String = ""
    var confidence: Int = 0
    var color: String = ""
    var body: String = ""
    var plate: String = ""
    var labels: [String] = []
    var texts: [String] = []
    var latitude: Double?
    var longitude: Double?
    var address: String = ""
    var photoFile: String = ""

    var title: String {
        model.isEmpty ? brand : "\(brand) \(model)"
    }
}

// MARK: - Kamera

final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    @Published var isRunning = false
    @Published var errorText: String?
    @Published var capturedImage: UIImage?

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private var configured = false

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.configureAndRun() }
                    else { self?.errorText = "Kameras atļauja liegta. Ieslēdz to iestatījumos." }
                }
            }
        default:
            errorText = "Kameras atļauja liegta. Ieslēdz to iestatījumos."
        }
    }

    private func configureAndRun() {
        if !configured {
            session.beginConfiguration()
            session.sessionPreset = .photo
            if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
               let input = try? AVCaptureDeviceInput(device: device),
               session.canAddInput(input) {
                session.addInput(input)
            } else {
                errorText = "Kameru neizdevās atrast."
            }
            if session.canAddOutput(photoOutput) {
                session.addOutput(photoOutput)
            }
            session.commitConfiguration()
            configured = true
        }
        if !session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.startRunning()
                DispatchQueue.main.async { self?.isRunning = true }
            }
        }
    }

    func stop() {
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.stopRunning()
                DispatchQueue.main.async { self?.isRunning = false }
            }
        }
    }

    func capture() {
        guard session.isRunning else {
            errorText = "Kamera vēl nav ieslēgta."
            return
        }
        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error = error {
            DispatchQueue.main.async { self.errorText = "Foto neizdevās: \(error.localizedDescription)" }
            return
        }
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else { return }
        DispatchQueue.main.async { self.capturedImage = image }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        context.coordinator.layer = layer
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.layer?.frame = uiView.bounds
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var layer: AVCaptureVideoPreviewLayer?
    }
}

// MARK: - GPS

final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var location: CLLocation?
    @Published var address: String = ""
    @Published var errorText: String?

    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var lastGeocode: Date?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
    }

    func start() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        location = loc
        if let last = lastGeocode, Date().timeIntervalSince(last) < 20 { return }
        lastGeocode = Date()
        geocoder.reverseGeocodeLocation(loc) { [weak self] placemarks, _ in
            guard let p = placemarks?.first else { return }
            let parts = [p.thoroughfare, p.subThoroughfare, p.locality].compactMap { $0 }
            DispatchQueue.main.async { self?.address = parts.joined(separator: " ") }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        errorText = "GPS nav pieejams: \(error.localizedDescription)"
    }
}

// MARK: - Atpazīšana (lokāli, Vision)

enum Analyzer {
    // Markas un modeļi, ko meklē nolasītajā tekstā (uzraksti uz auto aizmugures)
    static let brands: [(brand: String, models: [String])] = [
        ("Škoda", ["OCTAVIA", "FABIA", "SUPERB", "KODIAQ", "KAROQ", "KAMIQ", "SCALA", "ENYAQ", "RAPID", "YETI"]),
        ("Volkswagen", ["GOLF", "PASSAT", "POLO", "TIGUAN", "TOUAREG", "TOURAN", "CADDY", "TRANSPORTER", "ARTEON", "T-ROC", "ID.4", "ID.3"]),
        ("Toyota", ["COROLLA", "CAMRY", "RAV4", "YARIS", "AURIS", "AVENSIS", "LAND CRUISER", "HILUX", "PRIUS", "C-HR"]),
        ("BMW", ["X1", "X3", "X5", "X6", "X7"]),
        ("Audi", ["A3", "A4", "A6", "A8", "Q3", "Q5", "Q7", "Q8", "E-TRON"]),
        ("Mercedes-Benz", ["SPRINTER", "VITO", "GLC", "GLE", "GLA"]),
        ("Tesla", ["MODEL 3", "MODEL Y", "MODEL S", "MODEL X"]),
        ("Volvo", ["XC40", "XC60", "XC90", "V40", "V60", "V90", "S60", "S90"]),
        ("Nissan", ["QASHQAI", "JUKE", "LEAF", "X-TRAIL", "MICRA", "NOTE"]),
        ("Peugeot", ["208", "308", "2008", "3008", "5008", "508", "PARTNER"]),
        ("Renault", ["CLIO", "MEGANE", "CAPTUR", "KADJAR", "TRAFIC", "MASTER", "KANGOO"]),
        ("Ford", ["FOCUS", "FIESTA", "MONDEO", "KUGA", "TRANSIT", "RANGER", "PUMA"]),
        ("Opel", ["ASTRA", "CORSA", "INSIGNIA", "MOKKA", "ZAFIRA", "VIVARO"]),
        ("Hyundai", ["I30", "TUCSON", "KONA", "SANTA FE", "IONIQ"]),
        ("Kia", ["CEED", "SPORTAGE", "SORENTO", "STONIC", "NIRO", "EV6"]),
        ("Mazda", ["CX-3", "CX-5", "CX-30"]),
        ("Honda", ["CIVIC", "CR-V", "JAZZ", "HR-V"]),
        ("Seat", ["LEON", "IBIZA", "ATECA", "ARONA", "TARRACO"]),
        ("Cupra", ["FORMENTOR", "LEON", "BORN"]),
        ("Dacia", ["DUSTER", "SANDERO", "LOGAN", "JOGGER"]),
        ("Citroën", ["BERLINGO", "C3", "C4", "C5"]),
        ("Fiat", ["500", "TIPO", "DUCATO", "DOBLO"]),
        ("Subaru", ["FORESTER", "OUTBACK", "LEGACY", "IMPREZA", "XV"]),
        ("Mitsubishi", ["OUTLANDER", "ASX", "PAJERO", "L200"]),
        ("Land Rover", ["DISCOVERY", "DEFENDER", "EVOQUE", "FREELANDER"]),
        ("Porsche", ["CAYENNE", "MACAN", "PANAMERA", "TAYCAN"]),
        ("Lexus", ["RX", "NX", "UX", "ES"]),
        ("Suzuki", ["VITARA", "SWIFT", "SX4", "JIMNY"]),
        ("Jeep", ["RENEGADE", "COMPASS", "WRANGLER", "CHEROKEE"])
    ]

    static let brandWords: [String: String] = [
        "SKODA": "Škoda", "VOLKSWAGEN": "Volkswagen", "TOYOTA": "Toyota", "BMW": "BMW",
        "AUDI": "Audi", "MERCEDES": "Mercedes-Benz", "TESLA": "Tesla", "VOLVO": "Volvo",
        "NISSAN": "Nissan", "PEUGEOT": "Peugeot", "RENAULT": "Renault", "FORD": "Ford",
        "OPEL": "Opel", "HYUNDAI": "Hyundai", "KIA": "Kia", "MAZDA": "Mazda",
        "HONDA": "Honda", "SEAT": "Seat", "CUPRA": "Cupra", "DACIA": "Dacia",
        "CITROEN": "Citroën", "FIAT": "Fiat", "SUBARU": "Subaru", "MITSUBISHI": "Mitsubishi",
        "PORSCHE": "Porsche", "LEXUS": "Lexus", "SUZUKI": "Suzuki", "JEEP": "Jeep"
    ]

    static func analyze(image: UIImage, location: CLLocation?, address: String,
                        completion: @escaping (ScanResult) -> Void) {
        guard let cg = image.cgImage else {
            completion(ScanResult())
            return
        }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        var result = ScanResult()
        result.latitude = location?.coordinate.latitude
        result.longitude = location?.coordinate.longitude
        result.address = address
        result.color = dominantColorName(image: image)

        let classify = VNClassifyImageRequest()
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = .accurate
        ocr.usesLanguageCorrection = false
        ocr.minimumTextHeight = 0.01

        let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
        DispatchQueue.global(qos: .userInitiated).async {
            try? handler.perform([classify, ocr])

            if let observations = classify.results {
                let top = observations.filter { $0.confidence > 0.05 }.prefix(8)
                result.labels = top.map { "\($0.identifier) \(Int($0.confidence * 100))%" }
                let ids = top.map { $0.identifier.lowercased() }
                if ids.contains(where: { $0.contains("pickup") }) { result.body = "pikaps" }
                else if ids.contains(where: { $0.contains("minivan") || $0.contains("van") }) { result.body = "minivens / furgons" }
                else if ids.contains(where: { $0.contains("convertible") }) { result.body = "kabriolets" }
                else if ids.contains(where: { $0.contains("limousine") }) { result.body = "sedans / limuzīns" }
                else if ids.contains(where: { $0.contains("sports car") || $0.contains("racer") }) { result.body = "sporta auto" }
                else if ids.contains(where: { $0.contains("car") || $0.contains("automobile") }) { result.body = "vieglais auto" }
                if let carObs = observations.first(where: {
                    $0.identifier.lowercased().contains("car") || $0.identifier.lowercased().contains("automobile")
                }) {
                    result.confidence = Int(carObs.confidence * 100)
                }
            }

            var texts: [String] = []
            if let observations = ocr.results {
                for obs in observations {
                    if let candidate = obs.topCandidates(1).first {
                        texts.append(candidate.string)
                    }
                }
            }
            result.texts = texts

            let joined = texts.joined(separator: " ").uppercased()
                .folding(options: .diacriticInsensitive, locale: nil)

            // Numurzīme (LV formāts, piem. AB-1234 vai AB1234)
            if let plate = findPlate(in: joined) {
                result.plate = plate
            }

            // Marka/modelis no uzrakstiem
            var foundBrand: String?
            var foundModel: String?
            for (word, brand) in brandWords where joined.contains(word) {
                foundBrand = brand
                break
            }
            for entry in brands {
                for model in entry.models where joined.contains(model) {
                    foundBrand = entry.brand
                    foundModel = model.capitalized
                    break
                }
                if foundModel != nil { break }
            }
            if let brand = foundBrand {
                result.brand = brand
                result.model = foundModel ?? ""
                result.confidence = max(result.confidence, foundModel != nil ? 90 : 75)
            } else if result.body.isEmpty && result.labels.isEmpty {
                result.brand = "Auto neatpazina"
                result.confidence = 0
            } else {
                result.brand = "Auto (marku nenolasīja)"
            }

            DispatchQueue.main.async { completion(result) }
        }
    }

    static func findPlate(in text: String) -> String? {
        let pattern = "\\b[A-Z]{2}[- ]?[0-9]{3,4}\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let r = Range(match.range, in: text) else { return nil }
        return String(text[r]).replacingOccurrences(of: " ", with: "-")
    }

    static func dominantColorName(image: UIImage) -> String {
        guard let cg = image.cgImage else { return "" }
        let ci = CIImage(cgImage: cg)
        let extent = ci.extent
        let crop = CGRect(x: extent.midX - extent.width * 0.15,
                          y: extent.midY - extent.height * 0.15,
                          width: extent.width * 0.3,
                          height: extent.height * 0.3)
        let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci.cropped(to: crop),
            kCIInputExtentKey: CIVector(cgRect: crop)
        ])
        guard let output = filter?.outputImage else { return "" }
        var bitmap = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        context.render(output, toBitmap: &bitmap, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        let r = Double(bitmap[0]) / 255, g = Double(bitmap[1]) / 255, b = Double(bitmap[2]) / 255
        let maxC = max(r, g, b), minC = min(r, g, b)
        if maxC < 0.15 { return "melna" }
        if minC > 0.85 { return "balta" }
        if maxC - minC < 0.08 { return maxC > 0.6 ? "sudraba / pelēka" : "pelēka" }
        if r > g && r > b { return g > b + 0.15 ? "oranža / dzeltena" : "sarkana" }
        if g > r && g > b { return "zaļa" }
        if b > r && b > g { return "zila" }
        return ""
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

// MARK: - Vēsture

final class HistoryStore: ObservableObject {
    @Published var items: [ScanResult] = []

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var indexURL: URL { docs.appendingPathComponent("scans.json") }

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ScanResult].self, from: data) else { return }
        items = decoded
    }

    func add(_ result: ScanResult, image: UIImage) {
        var r = result
        let name = "\(r.id.uuidString).jpg"
        if let data = image.jpegData(compressionQuality: 0.7) {
            try? data.write(to: docs.appendingPathComponent(name))
            r.photoFile = name
        }
        items.insert(r, at: 0)
        save()
    }

    func photo(for result: ScanResult) -> UIImage? {
        guard !result.photoFile.isEmpty,
              let data = try? Data(contentsOf: docs.appendingPathComponent(result.photoFile)) else { return nil }
        return UIImage(data: data)
    }

    func clear() {
        for item in items where !item.photoFile.isEmpty {
            try? FileManager.default.removeItem(at: docs.appendingPathComponent(item.photoFile))
        }
        items = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL)
        }
    }
}

// MARK: - Ekrāns

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var location = LocationManager()
    @StateObject private var history = HistoryStore()
    @State private var lastResult: ScanResult?
    @State private var analyzing = false
    @State private var autoScan = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var selected: ScanResult?

    private let timer = Timer.publish(every: 8, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    gpsCard
                    cameraCard
                    controls
                    if analyzing {
                        ProgressView("Atpazīstu…")
                    }
                    if let result = lastResult {
                        resultCard(result)
                    }
                    historySection
                }
                .padding()
            }
            .navigationTitle("Auto skeneris")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(role: .destructive) { history.clear() } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
        .onAppear {
            camera.start()
            location.start()
        }
        .onDisappear { camera.stop() }
        .onReceive(timer) { _ in
            if autoScan && !analyzing { camera.capture() }
        }
        .onChange(of: camera.capturedImage) { image in
            if let image = image { analyze(image) }
        }
        .onChange(of: pickerItem) { item in
            guard let item = item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    analyze(image)
                }
            }
        }
        .sheet(item: $selected) { result in
            detailView(result)
        }
    }

    private var gpsCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let loc = location.location {
                Text("GPS: \(loc.coordinate.latitude, specifier: "%.5f"), \(loc.coordinate.longitude, specifier: "%.5f")")
                    .font(.subheadline).bold()
                Text("Precizitāte ±\(Int(max(loc.horizontalAccuracy, 0))) m · Ātrums \(loc.speed >= 0 ? Int(loc.speed * 3.6) : 0) km/h")
                    .font(.caption).foregroundColor(.secondary)
                if !location.address.isEmpty {
                    Text(location.address).font(.caption)
                }
            } else {
                Text(location.errorText ?? "GPS meklē signālu…")
                    .font(.subheadline).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var cameraCard: some View {
        ZStack {
            CameraPreview(session: camera.session)
                .frame(height: 360)
                .cornerRadius(16)
            if !camera.isRunning {
                VStack(spacing: 12) {
                    Text("Pavērs kameru pret auto vai apkārtni — skeneris atpazīs marku, numurzīmi un uzrakstus.")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.white)
                        .padding(.horizontal)
                    Button("Ieslēgt kameru") { camera.start() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .overlay(
            Group {
                if let error = camera.errorText {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.orange)
                        .padding(8)
                        .background(Color.black.opacity(0.7))
                        .cornerRadius(8)
                        .padding(8)
                }
            }, alignment: .bottom
        )
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 16) {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Text("Foto").frame(minWidth: 70)
                }
                .buttonStyle(.bordered)

                Button {
                    camera.capture()
                } label: {
                    Text("SKENĒT")
                        .font(.headline)
                        .frame(width: 110, height: 56)
                }
                .buttonStyle(.borderedProminent)
                .disabled(analyzing)

                Button(camera.isRunning ? "Kamera izsl." : "Kamera") {
                    if camera.isRunning { camera.stop() } else { camera.start() }
                }
                .buttonStyle(.bordered)
            }
            Toggle("Automātiskā skenēšana ik pēc 8 sekundēm", isOn: $autoScan)
                .font(.subheadline)
        }
    }

    private func resultCard(_ result: ScanResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(result.title).font(.title3).bold()
            if result.confidence > 0 {
                Text("Pārliecība: \(result.confidence)%").font(.subheadline)
            }
            if !result.plate.isEmpty { Text("Numurzīme: \(result.plate)") }
            if !result.color.isEmpty { Text("Krāsa (aptuveni): \(result.color)") }
            if !result.body.isEmpty { Text("Virsbūve: \(result.body)") }
            if !result.labels.isEmpty {
                Text("Apkārtne: \(result.labels.joined(separator: ", "))")
                    .font(.caption).foregroundColor(.secondary)
            }
            if !result.texts.isEmpty {
                Text("Uzraksti: \(result.texts.joined(separator: " · "))")
                    .font(.caption).foregroundColor(.secondary)
            }
            Text("Marka tiek noteikta no uzrakstiem uz auto — ja uzraksta nav redzams, marka var palikt nezināma.")
                .font(.caption2).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Vēsture (\(history.items.count))").font(.headline)
            if history.items.isEmpty {
                Text("Vēl nav skenējumu.").foregroundColor(.secondary)
            }
            ForEach(history.items) { item in
                Button { selected = item } label: {
                    HStack(spacing: 10) {
                        if let photo = history.photo(for: item) {
                            Image(uiImage: photo)
                                .resizable().scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipped().cornerRadius(8)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).bold().foregroundColor(.primary)
                            Text("\(item.plate.isEmpty ? "" : item.plate + " · ")\(item.address)")
                                .font(.caption).foregroundColor(.secondary)
                            Text(item.date, style: .time)
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if item.confidence > 0 {
                            Text("\(item.confidence)%").foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailView(_ result: ScanResult) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let photo = history.photo(for: result) {
                    Image(uiImage: photo).resizable().scaledToFit().cornerRadius(12)
                }
                resultCard(result)
                if let lat = result.latitude, let lon = result.longitude {
                    Text("GPS: \(lat, specifier: "%.5f"), \(lon, specifier: "%.5f")")
                    if let url = URL(string: "https://maps.apple.com/?q=\(lat),\(lon)") {
                        Link("Atvērt kartē", destination: url)
                    }
                }
            }
            .padding()
        }
    }

    private func analyze(_ image: UIImage) {
        analyzing = true
        Analyzer.analyze(image: image, location: location.location, address: location.address) { result in
            analyzing = false
            lastResult = result
            history.add(result, image: image)
        }
    }
}
