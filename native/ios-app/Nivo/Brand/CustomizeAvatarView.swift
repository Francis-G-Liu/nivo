import PhotosUI
import SwiftUI

/// Today AI–inspired customization screen: centered white-backed circular avatar, "Change" pill,
/// and a single rounded card row for editing the assistant's display name.
struct CustomizeAvatarView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var profile = AvatarProfileStore.shared
    @State private var showingPicker = false
    @State private var showingNameEditor = false
    @State private var draftName = ""

    var body: some View {
        ZStack {
            HomeBackdrop(home: true, working: false)
            VStack(spacing: 22) {
                Spacer().frame(height: 16)

                // Large white-backed circular avatar (Today AI style).
                AvatarCircleView(image: profile.customImage, mood: .ready, side: 128)

                Button {
                    showingPicker = true
                } label: {
                    Label("Change", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .padding(.horizontal, 18)
                        .frame(minHeight: 40)
                        .glassSurface(in: Capsule(), fallback: .card)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("avatar.customize.change")

                Button {
                    draftName = profile.effectiveName
                    showingNameEditor = true
                } label: {
                    HStack {
                        Text("Name")
                            .font(.body)
                            .foregroundStyle(Color(.label))
                        Spacer()
                        Text(verbatim: profile.effectiveName)
                            .font(.body)
                            .foregroundStyle(Color(.secondaryLabel))
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous), fallback: .card)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .accessibilityIdentifier("avatar.customize.name")

                Spacer()
            }
        }
        .navigationTitle("Customize")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showingPicker) {
            FullscreenAvatarPicker(profile: profile)
        }
        .alert("Edit Name", isPresented: $showingNameEditor) {
            TextField("Name", text: $draftName)
            Button("Save") {
                profile.displayName = draftName
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Today AI–style crisp circular white-backed avatar container with soft shadow.
struct AvatarCircleView: View {
    var image: UIImage?
    var mood: NivoMood
    var side: CGFloat
    var showEditBadge = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .background(Color.white)
                        .clipShape(Circle())
                } else {
                    ZStack {
                        Circle().fill(scheme == .dark ? Color.white.opacity(0.94) : Color.white)
                        NivoPortrait(mood: mood, side: side * 0.92)
                    }
                    .frame(width: side, height: side)
                    .clipShape(Circle())
                }
            }
            .shadow(
                color: scheme == .dark ? Color(hex: 0x8D7BB8).opacity(0.28) : Color(hex: 0x303456).opacity(0.14),
                radius: side > 70 ? 12 : 7,
                y: 4
            )

            if showEditBadge {
                Image(systemName: "pencil")
                    .font(.system(size: max(11, side * 0.14), weight: .semibold))
                    .foregroundStyle(Color(.label))
                    .frame(width: max(26, side * 0.30), height: max(26, side * 0.30))
                    .glassSurface(in: Circle(), fallback: .card)
                    .offset(x: 2, y: 2)
            }
        }
    }
}

/// Fullscreen black avatar picker matching Today AI: close button top-left, square preview,
/// and two bottom glass pills ("Use Default" / "Upload Photo").
private struct FullscreenAvatarPicker: View {
    var profile: AvatarProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedItem: PhotosPickerItem?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Close"))
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                AvatarCircleView(image: profile.customImage, mood: .ready, side: 260)

                Spacer()

                HStack(spacing: 12) {
                    Button {
                        profile.resetAvatar()
                        dismiss()
                    } label: {
                        Text("Use Default")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .frame(minHeight: 46)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    PhotosPicker(selection: $selectedItem, matching: .images) {
                        Label("Upload Photo", systemImage: "photo")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .frame(minHeight: 46)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                }
                .padding(.bottom, 32)
            }
        }
        .onChange(of: selectedItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    profile.saveAvatar(image)
                    dismiss()
                }
            }
        }
    }
}
