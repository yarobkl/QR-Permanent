import SwiftUI
import SwiftData

struct CodesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \QRCodeItem.createdAt, order: .reverse) private var codes: [QRCodeItem]
    @State private var searchText = ""
    @State private var selectedCode: QRCodeItem?

    private var filteredCodes: [QRCodeItem] {
        guard !searchText.isEmpty else { return codes }
        return codes.filter { $0.title.localizedCaseInsensitiveContains(searchText) || $0.type.shortTitle.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if codes.isEmpty {
                    ContentUnavailableView("Aucun QR Code enregistré", systemImage: "qrcode", description: Text("Créez votre premier QR Code permanent depuis l’onglet Créer."))
                } else if filteredCodes.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        if !favoriteCodes.isEmpty {
                            Section("Favoris") { rows(for: favoriteCodes) }
                        }
                        if !regularCodes.isEmpty {
                            Section("Récents") { rows(for: regularCodes) }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Mes Codes")
            .searchable(text: $searchText, prompt: "Rechercher un QR Code")
            .sheet(item: $selectedCode) { code in QRCodeDetailView(code: code) }
        }
    }

    private var favoriteCodes: [QRCodeItem] { filteredCodes.filter(\.isFavorite) }
    private var regularCodes: [QRCodeItem] { filteredCodes.filter { !$0.isFavorite } }

    @ViewBuilder
    private func rows(for items: [QRCodeItem]) -> some View {
        ForEach(items) { code in
            Button { selectedCode = code } label: { QRCodeRow(code: code) }
                .buttonStyle(.plain)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        code.isFavorite.toggle()
                        code.updatedAt = .now
                        try? modelContext.save()
                    } label: {
                        Label(code.isFavorite ? "Retirer" : "Épingler", systemImage: code.isFavorite ? "star.slash" : "star")
                    }
                    .tint(.yellow)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        modelContext.delete(code)
                        try? modelContext.save()
                    } label: { Label("Supprimer", systemImage: "trash") }
                    if let data = code.imageData, let image = UIImage(data: data) {
                        ShareLink(item: QRCodeExport(data: data), preview: SharePreview(code.title, image: Image(uiImage: image))) {
                            Label("Partager", systemImage: "square.and.arrow.up")
                        }
                        .tint(.blue)
                    }
                }
        }
    }
}

private struct QRCodeRow: View {
    let code: QRCodeItem

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let data = code.imageData, let image = UIImage(data: data) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                } else {
                    Image(systemName: code.type.symbolName).font(.title2)
                }
            }
            .frame(width: 52, height: 52)
            .background(.white, in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 5) {
                Text(code.title).font(.headline).foregroundStyle(.primary)
                HStack(spacing: 8) {
                    Label(code.type.shortTitle, systemImage: code.type.symbolName)
                    Text(code.createdAt, style: .date)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if code.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}
