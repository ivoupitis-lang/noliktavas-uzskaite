// Paņemt (Pas.) lieli, Pārv. mazāks — daudzums no Pas. kolonnas.
import SwiftUI
import VisionKit
import PhotosUI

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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                controls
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
