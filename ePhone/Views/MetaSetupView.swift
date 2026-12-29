//
//  MetaSetupView.swift
//  ePhone
//
//  Info screen for the Meta tile. Meta Horizon OS is a Quest VR system and
//  has no phone image, so this tile has no download. It explains why and
//  links to the community projects for Horizon OS on a phone and on a PC.
//

import SwiftUI

struct MetaSetupView: View {
    @Environment(\.presentationMode) private var presentationMode

    private let accent = Color(hex: "0081FB")

    var body: some View {
        NavigationView {
            ZStack {
                background
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        callout
                        guideSection
                        footer
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("Meta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .appAppearance()
    }

    private var background: some View {
        ZStack {
            Color.appBackground
            RadialGradient(colors: [accent.opacity(0.16), Color.clear],
                           center: .topTrailing, startRadius: 10, endRadius: 520)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.14))
                    .frame(width: 46, height: 46)
                Image(systemName: "infinity")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(accent)
            }

            Text("Meta Horizon OS")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .foregroundColor(.appText)
                .fixedSize(horizontal: false, vertical: true)

            Text("No phone image. Horizon OS runs on Quest VR headsets. Community projects run parts of it on a PC or a phone.")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(.appText.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var callout: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WHY THERE IS NO DOWNLOAD")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.5)
                .foregroundColor(.appText.opacity(0.35))

            Text("Meta Horizon OS is Android-based, but Meta makes it only for Quest headsets. It needs Quest hardware: the VR compositor, head tracking and Quest kernel drivers. No community build or GSI boots Horizon OS itself on a phone, so ePhone cannot offer a one-tap Meta phone. The phone projects below are the closest ones that exist.")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundColor(.appText.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.appCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(accent.opacity(0.18), lineWidth: 0.7)
                )
        )
    }

    private var guideSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ON A PHONE (NO OPERATING SYSTEM)")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.5)
                .foregroundColor(.appText.opacity(0.35))

            guideRow(system: "Metaport · Android phone (work in progress)",
                     source: "AkunDiscoRemake/Metaport22 on GitHub",
                     detail: "A compatibility layer for running Meta Horizon OS apps on an Android phone inside Cardboard, from your own Quest OTA and bought apps. No releases yet: the phone app is not built and the Horizon OS shims are unfinished.",
                     urlString: "https://github.com/AkunDiscoRemake/Metaport22")
            guideRow(system: "RVR · ARM64 phone or BlueStacks",
                     source: "alferiko/rvr-emulator-release on GitHub",
                     detail: "Runs four supported Quest VR games (Manta, PILO, Assassin's Creed Nexus VR, Asgard's Wrath 2) on an ARM64 phone or BlueStacks and streams them to SteamVR. A game runtime, not Horizon OS. Needs your own game files, a Windows PC and a SteamVR headset.",
                     urlString: "https://github.com/alferiko/rvr-emulator-release")

            Text("FULL HORIZON OS ON A COMPUTER")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.5)
                .foregroundColor(.appText.opacity(0.35))
                .padding(.top, 6)

            guideRow(system: "Prism · Windows PC",
                     source: "MIXIDtheSilly/Prism on GitHub",
                     detail: "Runs Meta's own Horizon OS from your Quest OTA in a window or a SteamVR headset. Source code on GitHub. No ready image.",
                     urlString: "https://github.com/MIXIDtheSilly/Prism")
            guideRow(system: "EmuXR2 · Apple silicon Mac",
                     source: "shlingusjambo-glitch/EmuXR2 on GitHub",
                     detail: "Runs Meta Quest 2 Horizon OS (v54 or v64) inside the Android Emulator. You patch an emulator image with your own Quest OTA. No ready image.",
                     urlString: "https://github.com/shlingusjambo-glitch/EmuXR2")
            guideRow(system: "OcuBox · Windows PC (research)",
                     source: "drycheetah84/OcuBox on GitHub",
                     detail: "An early research emulator for the Quest 2 system. It boots the Quest 2 kernel from your own OTA; it is not a full system.",
                     urlString: "https://github.com/drycheetah84/OcuBox")
        }
    }

    private func guideRow(system: String,
                          source: String,
                          detail: String,
                          urlString: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(system)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundColor(.appText.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Text(source)
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                .foregroundColor(.appText.opacity(0.42))
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                .foregroundColor(.appText.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
            if let url = URL(string: urlString) {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Text("Open the source page")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundColor(.appLink)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.appCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.appStroke, lineWidth: 0.7)
                )
        )
    }

    private var footer: some View {
        Text("ePhone does not host Meta firmware; Meta's terms apply. The Real systems sheet in the New ePhone chooser lists the same links.")
            .font(.system(size: 8.5, weight: .medium, design: .rounded))
            .foregroundColor(.appText.opacity(0.3))
            .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
struct MetaSetupView_Previews: PreviewProvider {
    static var previews: some View {
        MetaSetupView()
            .preferredColorScheme(.dark)
    }
}
#endif
