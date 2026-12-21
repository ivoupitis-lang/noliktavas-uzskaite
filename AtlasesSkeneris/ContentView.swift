// Paņemt (Pas.) lieli, Pārv. mazāks — daudzums no Pas. kolonnas.
import SwiftUI
import VisionKit
import PhotosUI
import AVFoundation
import UIKit

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var showScanner = false
    @State private var showManual = false
    @State private var editingRow: RowItem?
    @State private var search = ""
    @State private var onlyRemaining = false
    @State private var processing = false
    @State private var message: String?
    @State private var confirmClear = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showBarcode = false
    @State private var scannedCode: String?
    @State private var matchedRowID: UUID?

    private var visibleRows: [RowItem] {
        store.sortedRows.filter { row in
            if onlyRemaining && row.done { return false }
            if search.isEmpty { return true }
            let q = search.uppercased()
            return row.bin.uppercased().contains(q)
                || row.article.uppercased().contains(q)
                || row.sheet.uppercased().contains(q)
        }
    }

    /// Normalised code comparison: ignore spaces, hyphens, dots, case.
    private func normalizedCode(_ text: String) -> String {
        text.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Finds a row whose article / second article code matches the
    /// scanned barcode (exact token or contained code, min 5 chars).
    private func matchRow(for code: String) -> RowItem? {
        let needle = normalizedCode(code)
        guard needle.count >= 5 else { return nil }
        return store.sortedRows.first { row in
            let tokens = row.article.split(whereSeparator: { $0.isWhitespace })
                .map { normalizedCode(String($0)) }
            if tokens.contains(needle) { return true }
            let whole = normalizedCode(row.article)
            if whole.contains(needle) { return true }
            return tokens.contains { $0.count >= 5 && needle.contains($0) }
        }
    }

    private var matchedRow: RowItem? {
        guard let matchedRowID else { return nil }
        return store.rows.first { $0.id == matchedRowID }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                controls
                if let scannedCode { barcodeBanner(code: scannedCode) }
                if store.rows.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Atlases skeneris")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(role: .destructive) { confirmClear = true } label: {
                        Label("Jauna kārta", systemImage: "trash")
                    }
                    .disabled(store.rows.isEmpty)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showManual = true } label: {
                        Label("Pievienot", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showScanner) {
                DocumentScanner { images in
                    showScanner = false
                    process(images: images)
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showBarcode) {
                ZStack(alignment: .top) {
                    BarcodeScanner { code in
                        showBarcode = false
                        if let code {
                            scannedCode = code
                            matchedRowID = matchRow(for: code)?.id
                            if matchedRowID == nil { search = code }
                        }
                    }
                    .ignoresSafeArea()
                    VStack(spacing: 8) {
                        Text("Pavērs kameru pret preces svītrkodu")
                            .font(.headline)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                        Button("Atcelt") { showBarcode = false }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 24)
                }
            }
            .sheet(isPresented: $showManual) {
                RowForm(title: "Pievienot manuāli", bin: "", article: "", quantity: "1", parv: "") { bin, article, qty, parv in
                    store.addManual(bin: bin, article: article, quantity: qty, parvQuantity: parv)
                }
            }
            .sheet(item: $editingRow) { row in
                RowForm(title: "Labot pozīciju", bin: row.bin, article: row.article,
                        quantity: row.quantity, parv: row.parvQuantity) { bin, article, qty, parv in
                    var updated = row
                    updated.bin = bin.uppercased()
                    updated.article = article
                    updated.quantity = qty
                    updated.parvQuantity = parv
                    store.update(updated)
                }
            }
            .alert("Atlases skeneris", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("Labi", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
            .confirmationDialog("Sākt jaunu kārtu? Viss saraksts tiks notīrīts.",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Notīrīt visu", role: .destructive) { store.clearAll() }
                Button("Atcelt", role: .cancel) {}
            }
            .overlay {
                if processing {
                    ZStack {
                        Color.black.opacity(0.35).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Nolasa lapas…").font(.headline)
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            if let next = store.nextRow {
                Text("NĀKAMAIS BINS").font(.caption).foregroundStyle(.secondary)
                Text(next.bin).font(.system(size: 54, weight: .bold, design: .rounded))
                if next.quantity == "?" {
                    Text("Paņemt: ? — daudzumu nenolasīja, pārbaudi lapā")
                        .font(.title3.bold()).foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Paņemt: \(next.quantity) gab.")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                }
                Text(next.article.isEmpty ? "Artikulu nenolasīja" : next.article)
                    .font(.headline)
                    .lineLimit(3).multilineTextAlignment(.center)
                Text(next.parvQuantity.isEmpty
                     ? "Lapa \(next.sheet)"
                     : "Pārv.: \(next.parvQuantity)  ·  Lapa \(next.sheet)")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    store.markDone(next.id)
                } label: {
                    Label("Paņemts", systemImage: "checkmark.circle.fill")
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            } else if !store.rows.isEmpty {
                Text("Viss paņemts! 🎉").font(.title.bold())
            }
            if !store.rows.isEmpty {
                ProgressView(value: Double(store.doneCount), total: Double(max(store.rows.count, 1)))
                Text("\(store.doneCount) / \(store.rows.count) pozīcijas · \(store.sheets.count) lapas")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    if VNDocumentCameraViewController.isSupported {
                        showScanner = true
                    } else {
                        message = "Šajā ierīcē dokumentu skenēšana nav pieejama. Izmanto foto no galerijas."
                    }
                } label: {
                    Label("Skenēt lapu", systemImage: "doc.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)

                PhotosPicker(selection: $photoItems, maxSelectionCount: 100, matching: .images) {
                    Label("Foto", systemImage: "photo.on.rectangle")
                        .font(.headline)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
                .onChange(of: photoItems) { items in
                    guard !items.isEmpty else { return }
                    loadPhotos(items)
                    photoItems = []
                }
            }
            Button {
                showBarcode = true
            } label: {
                Label("Skenēt preces svītrkodu", systemImage: "barcode.viewfinder")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)
            HStack {
                TextField("Meklēt pēc Bin vai artikula", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                Toggle("Atlikušās", isOn: $onlyRemaining)
                    .fixedSize()
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "doc.viewfinder").font(.system(size: 56)).foregroundStyle(.secondary)
            Text("Vēl nav nevienas lapas").font(.headline)
            Text("Nospied “Skenēt lapu” un nofotografē atlases lapas — kaut vai 100. Pozīcijas pašas sakārtosies pēc Bin.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            Spacer()
        }
    }

    private var list: some View {
        List {
            ForEach(visibleRows) { row in
                HStack(spacing: 12) {
                    Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(row.done ? .green : .secondary)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.bin).font(.headline.monospaced())
                        Text(row.article.isEmpty ? "Artikulu nenolasīja" : row.article)
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Paņemt ×\(row.quantity)")
                            .font(.title3.bold())
                            .foregroundStyle(row.quantity == "?" ? .orange : .primary)
                        if !row.parvQuantity.isEmpty {
                            Text("Pārv. \(row.parvQuantity)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Lapa \(row.sheet)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .opacity(row.done ? 0.45 : 1)
                .listRowBackground(row.id == matchedRowID
                                   ? Color.green.opacity(0.25) : Color.clear)
                .contentShape(Rectangle())
                .onTapGesture { store.toggleDone(row.id) }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { store.delete(row.id) } label: {
                        Label("Dzēst", systemImage: "trash")
                    }
                    Button { editingRow = row } label: {
                        Label("Labot", systemImage: "pencil")
                    }
                    .tint(.orange)
                }
            }
        }
        .listStyle(.plain)
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        processing = true
        Task {
            var images: [UIImage] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    images.append(image)
                }
            }
            await MainActor.run { process(images: images) }
        }
    }

    private func process(images: [UIImage]) {
        guard !images.isEmpty else {
            processing = false
            return
        }
        processing = true
        var index = 0
        var addedTotal = 0
        var duplicates = 0
        var emptyPages = 0
        var emptySample: [String] = []

        func next() {
            if index >= images.count {
                processing = false
                var parts: [String] = []
                if addedTotal > 0 { parts.append("Pievienotas \(addedTotal) pozīcijas.") }
                let unread = store.rows.filter { $0.quantity == "?" }.count
                if unread > 0 {
                    parts.append("\(unread) pozīcijām daudzumu nenolasīja (rāda ?) — pārbaudi tās lapā.")
                }
                if duplicates > 0 { parts.append("\(duplicates) lapa(s) jau bija noskenēta(s) — izlaista(s).") }
                if emptyPages > 0 {
                    parts.append("\(emptyPages) lapā(s) neatrada nevienu Bin — pamēģini tuvāk un taisnāk.")
                    if emptySample.isEmpty {
                        parts.append("OCR neko nenolasīja — foto varbūt pārāk tumšs vai izplūdis.")
                    } else {
                        let sample = String(emptySample.joined(separator: " | ").prefix(500))
                        parts.append("Nolasītais teksts: \(sample)")
                    }
                }
                if parts.isEmpty { parts.append("Neko nepievienoja.") }
                message = parts.joined(separator: "\n")
                return
            }
            let image = images[index]
            index += 1
            OCR.cells(in: image) { cells in
                let lines = OCR.lines(from: cells)
                let code = OCR.sheetCode(from: lines)
                let parsed = OCR.parse(cells: cells, sheet: code)
                if parsed.isEmpty {
                    emptyPages += 1
                    if emptySample.isEmpty { emptySample = lines }
                } else {
                    let added = store.addSheet(code: code, newRows: parsed)
                    if added < 0 { duplicates += 1 } else { addedTotal += added }
                }
                next()
            }
        }
        next()
    }
}

struct RowForm: View {
    let title: String
    @State var bin: String
    @State var article: String
    @State var quantity: String
    @State var parv: String
    let onSave: (String, String, String, String) -> Void
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Bin (piem. B11K42)", text: $bin)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                TextField("Artikuls / nosaukums", text: $article)
                TextField("Paņemt (Pas.)", text: $quantity)
                    .keyboardType(.numberPad)
                TextField("Pārv. (nav obligāts)", text: $parv)
                    .keyboardType(.numberPad)
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Atcelt") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Saglabāt") {
                        onSave(bin.trimmingCharacters(in: .whitespaces),
                               article,
                               quantity.isEmpty ? "1" : quantity,
                               parv.trimmingCharacters(in: .whitespaces))
                        dismiss()
                    }
                    .disabled(bin.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct DocumentScanner: UIViewControllerRepresentable {
    let onFinish: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([UIImage]) -> Void
        init(onFinish: @escaping ([UIImage]) -> Void) { self.onFinish = onFinish }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            var images: [UIImage] = []
            for i in 0..<scan.pageCount {
                images.append(scan.imageOfPage(at: i))
            }
            onFinish(images)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish([])
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFailWithError error: Error) {
            onFinish([])
        }
    }
}


extension ContentView {
    @ViewBuilder
    func barcodeBanner(code: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Svītrkods: \(code)", systemImage: "barcode")
                    .font(.headline.monospaced())
                    .textSelection(.enabled)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                } label: {
                    Label("Kopēt", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                Button {
                    scannedCode = nil
                    matchedRowID = nil
                    if search == code { search = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
            }
            if let row = matchedRow {
                Text("Atrasts sarakstā: Bins \(row.bin) · Paņemt ×\(row.quantity) · Lapa \(row.sheet)")
                    .font(.subheadline.bold())
                    .foregroundStyle(.green)
                Text(row.article).font(.subheadline).lineLimit(3)
                if row.done {
                    Text("Jau atzīmēts kā paņemts ✓").foregroundStyle(.secondary)
                } else {
                    Button {
                        store.markDone(row.id)
                    } label: {
                        Label("Paņemts", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Text("Šāds kods sarakstā nav atrasts. Kods ielikts meklēšanā — pārbaudi artikulu vai otro artikulu lapā.")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

/// Live camera barcode scanner: EAN-13/EAN-8/UPC-E, Code 128/39,
/// ITF, QR and other common product codes via AVFoundation metadata.
struct BarcodeScanner: UIViewControllerRepresentable {
    let onFinish: (String?) -> Void

    func makeUIViewController(context: Context) -> BarcodeViewController {
        let vc = BarcodeViewController()
        vc.onFinish = onFinish
        return vc
    }

    func updateUIViewController(_ uiViewController: BarcodeViewController, context: Context) {}
}

final class BarcodeViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onFinish: ((String?) -> Void)?
    private let session = AVCaptureSession()
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            finish(nil)
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            finish(nil)
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.ean13, .ean8, .upce, .code128, .code39,
                                      .code39Mod43, .code93, .itf14,
                                      .interleaved2of5, .qr, .pdf417,
                                      .aztec, .dataMatrix]
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        DispatchQueue.global(qos: .userInitiated).async { [session] in
            session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.layer.sublayers?.first?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.stopRunning()
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let code = object.stringValue, !code.isEmpty else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        finish(code)
    }

    private func finish(_ code: String?) {
        guard !finished else { return }
        finished = true
        onFinish?(code)
    }
}
