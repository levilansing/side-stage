import AppKit
import SwiftUI

public struct OnboardingWindowView: View {
    public let onFinish: () -> Void

    @Bindable private var settings = StageCoordinator.shared.settings
    private let coordinator = StageCoordinator.shared
    private let permissions = PermissionsManager.shared

    @State private var currentStep: Int = 0
    @State private var tourTopicIndex: Int = 0

    public init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    private let stepTitles = [
        "1. Accessibility",
        "2. Screen Recording",
        "3. How It Works",
        "4. Ready"
    ]

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderAndStepper
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 14)

            Divider().opacity(0.35)

            ScrollView(.vertical) {
                Group {
                    switch currentStep {
                    case 0:
                        accessibilityStepView
                    case 1:
                        screenRecordingStepView
                    case 2:
                        howItWorksTourView
                    default:
                        finishPreferencesStepView
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.35)

            bottomNavigationFooter
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(minWidth: 660, idealWidth: 720, maxWidth: .infinity, minHeight: 500, idealHeight: 600, maxHeight: .infinity)
        .onAppear {
            // Smart initial step selection (resumes cleanly after Screen Recording relaunch!)
            if settings.onboardingStep >= 2 && permissions.allCorePermissionsGranted {
                currentStep = min(3, settings.onboardingStep)
            } else if !permissions.hasAccessibility {
                currentStep = 0
            } else if !permissions.hasScreenRecording {
                currentStep = 1
            } else {
                currentStep = max(2, min(3, settings.onboardingStep))
            }
        }
        .onChange(of: currentStep) { _, newVal in
            settings.onboardingStep = newVal
        }
        .onChange(of: permissions.hasAccessibility) { _, granted in
            if granted && currentStep == 0 {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                    currentStep = permissions.hasScreenRecording ? 2 : 1
                }
            }
        }
        .onChange(of: permissions.hasScreenRecording) { _, granted in
            if granted && currentStep == 1 {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                    currentStep = 2
                }
            }
        }
    }

    // MARK: - Top Header & Stepper

    private var topHeaderAndStepper: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                StageBrandGlyph(size: 38, isActive: true)
                    .padding(9)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("SideStage Setup & Guided Tour")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                    Text("Grant the two macOS window permissions and walk through your new Stage Manager.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                ForEach(0..<stepTitles.count, id: \.self) { idx in
                    let isSelected = (currentStep == idx)
                    let isCompleted = isStepCompleted(idx)

                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                            currentStep = idx
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isCompleted {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.system(size: 12))
                            }
                            Text(stepTitles[idx])
                                .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .background(
                        isSelected ? Color.accentColor.opacity(0.24) : Color.clear,
                        in: Capsule()
                    )
                    .glassEffect(.regular, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.18), lineWidth: isSelected ? 1.5 : 0.7)
                    }
                }
            }
        }
    }

    private func isStepCompleted(_ idx: Int) -> Bool {
        switch idx {
        case 0: return permissions.hasAccessibility
        case 1: return permissions.hasScreenRecording
        case 2: return currentStep > 2
        default: return settings.hasCompletedOnboarding
        }
    }

    // MARK: - Step 1: Accessibility Walkthrough

    private var accessibilityStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            liveStatusBanner(
                granted: permissions.hasAccessibility,
                grantedText: "Accessibility Access Granted — Window management is active!",
                pendingText: "Waiting for Accessibility permission in macOS System Settings…"
            )

            Text("Why SideStage needs Accessibility")
                .font(.system(size: 15, weight: .semibold))

            Text("macOS requires Accessibility access so SideStage can detect when you drag a window, snap and resize tiled stage layouts smoothly, and return windows to their stage after Fullscreen.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)

            // Visual Step-by-Step Guide Card
            VStack(alignment: .leading, spacing: 12) {
                numberedInstruction(
                    number: "1",
                    title: "Click \"Open Accessibility Settings\" below",
                    detail: "macOS will open System Settings → Privacy & Security → Accessibility right beside this window."
                )
                numberedInstruction(
                    number: "2",
                    title: "Toggle \"SideStage\" ON in the list",
                    detail: "Authenticate with Touch ID or your Mac password when prompted."
                )
                numberedInstruction(
                    number: "3",
                    title: "Don't see SideStage in the list yet?",
                    detail: "Click \"Reveal SideStage.app in Finder\" below and drag SideStage.app directly into the System Settings list."
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            HStack(spacing: 12) {
                Button {
                    permissions.requestAccessibility()
                } label: {
                    Label("Open Accessibility Settings", systemImage: "hand.raised.fill")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    permissions.revealAppBundleInFinder()
                } label: {
                    Label("Reveal SideStage.app in Finder", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    // MARK: - Step 2: Screen Recording Walkthrough

    private var screenRecordingStepView: some View {
        VStack(alignment: .leading, spacing: 15) {
            liveStatusBanner(
                granted: permissions.hasScreenRecording,
                grantedText: "Screen Recording Granted — Live thumbnails & 120Hz crossfades ready!",
                pendingText: "Waiting for Screen Recording permission (enables live stage previews)…"
            )

            Text("Why SideStage needs Screen Recording")
                .font(.system(size: 15, weight: .semibold))

            Text("SideStage never records or saves your screen externally. It uses Apple's ScreenCaptureKit to keep inactive stage thumbnails updating live (e.g. incoming chat messages) and to crossfade browser resizes smoothly without jitter.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 11) {
                numberedInstruction(
                    number: "1",
                    title: "Click \"Open Screen Recording Settings\"",
                    detail: "This registers SideStage with ScreenCaptureKit and opens System Settings → Privacy & Security → Screen Recording."
                )
                numberedInstruction(
                    number: "2",
                    title: "Toggle \"SideStage\" ON (or drag SideStage.app in from Finder)",
                    detail: "macOS will display a prompt saying SideStage needs to quit and reopen."
                )
                numberedInstruction(
                    number: "3",
                    title: "Click \"Quit & Reopen\" (or \"Relaunch & Continue Tour\" below)",
                    detail: "SideStage remembers your place and will reopen right into Step 3 of this tour!"
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            HStack(spacing: 10) {
                Button {
                    settings.onboardingStep = 2
                    permissions.requestScreenRecording()
                } label: {
                    Label("Open Screen Recording Settings", systemImage: "rectangle.dashed.badge.record")
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    permissions.revealAppBundleInFinder()
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    settings.onboardingStep = 2
                    permissions.relaunchApplication()
                } label: {
                    Label("Relaunch & Continue Tour", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    // MARK: - Step 3: Interactive Visual Tour

    private var howItWorksTourView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Picker("", selection: $tourTopicIndex) {
                    Text("1. Drag & Layout").tag(0)
                    Text("2. Resize & Edge Pop-Up").tag(1)
                    Text("3. Live Previews & Pinning").tag(2)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 460)

                Spacer(minLength: 4)

                Button {
                    coordinator.pulseHighlightRail()
                } label: {
                    Label("Spotlight Stage Rail", systemImage: "sparkles")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .controlSize(.regular)
                .fixedSize()
                .help("Flashes a glowing highlight around the Stage Rail on your display")
            }

            ZStack(alignment: .topLeading) {
                if tourTopicIndex == 0 {
                    tourCardDragAndCompose
                } else if tourTopicIndex == 1 {
                    tourCardResizeAndEdgePull
                } else {
                    tourCardLiveAndPinning
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: tourTopicIndex)
        }
    }

    private var tourCardDragAndCompose: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    LayoutOperationVectorIcon(operation: .newStage, isSelected: true, size: CGSize(width: 34, height: 24))
                    LayoutOperationVectorIcon(operation: .splitStage(axis: .horizontal, insertFirst: false), isSelected: true, size: CGSize(width: 34, height: 24))
                    LayoutOperationVectorIcon(operation: .splitStage(axis: .vertical, insertFirst: false), isSelected: true, size: CGSize(width: 34, height: 24))
                    LayoutOperationVectorIcon(operation: .applyPreset(.mainLeftStackRight), isSelected: true, size: CGSize(width: 34, height: 24))
                }
                .padding(8)
                .glassEffect(.regular, in: Capsule())
                Spacer()
            }

            bulletPoint(
                icon: "hand.draw.fill",
                title: "Move Windows Normally — Zero Dodging Required",
                body: "Drag and release windows anywhere on your screen (even across the stage area or against macOS screen edges to snap/fullscreen natively). SideStage never hijacks normal window moves."
            )
            bulletPoint(
                icon: "square.grid.2x2.fill",
                title: "Centered Square Mini-Stage Drop Zone & Sidebar New Stage",
                body: "While dragging a window, hover inside the centered Square Mini-Stage card — existing windows appear as gray boxes so you can align Left/Right/Top/Bottom right inside the square, or drop onto the Sidebar for a New Stage!"
            )
            bulletPoint(
                icon: "pip.exit",
                title: "Pull Any Window Out Effortlessly",
                body: "Grab any staged window's titlebar, drag it outside the stage area, and let go — it detaches back into a normal floating window while remaining stage windows smoothly expand."
            )
        }
    }

    private var tourCardResizeAndEdgePull: some View {
        VStack(alignment: .leading, spacing: 14) {
            bulletPoint(
                icon: "arrow.left.and.right.righttriangle.left.righttriangle.right.fill",
                title: "Resize the Whole Stage & Internal Splits",
                body: "Hover the inner boundary of your Stage to grab the glowing glass resize handle (set 40%, 50%, or any width). In multi-window stages, drag the gap between tiled windows to adjust proportions on the fly."
            )
            bulletPoint(
                icon: "photo.badge.magnifyingglass",
                title: "Resize Thumbnails & Overflow Deck Stacking",
                body: "Drag the inner edge of the Stage Thumbnail Rail to make previews larger or more compact. Narrow stages automatically render taller previews, and overflowing stages stack into an interactive fanned deck."
            )
            bulletPoint(
                icon: "sidebar.right",
                title: "Auto-Hide Screen-Edge Pop-Up & Edge-Pull Dock",
                body: "Hide the sidebar to go 100% edge-to-edge: pushing your mouse against the screen edge pops up the sidebar as an overlay without resizing your stage, or click-drag inward from the edge to dock it!"
            )
        }
    }

    private var tourCardLiveAndPinning: some View {
        VStack(alignment: .leading, spacing: 14) {
            bulletPoint(
                icon: "message.badge.waveform.fill",
                title: "Live Background Chat & App Previews",
                body: "When you switch to another stage (or an Empty Stage), inactive stages keep rendering live updates — incoming Slack, Messages, or web chat activity appears right inside the rail thumbnails."
            )
            bulletPoint(
                icon: "pin.fill",
                title: "Pin Permanent Stages & Restore Browser Windows",
                body: "Click the Pin icon on any Stage Card (or right-click for options) to make it permanent. SideStage fingerprints multi-window browsers by URL & tab sets so restarting your Mac lets you restore & relaunch your pinned stages."
            )
            bulletPoint(
                icon: "arrow.up.left.and.arrow.down.right",
                title: "Native macOS Fullscreen Compatible",
                body: "Go fullscreen in any staged window whenever you like — when you exit fullscreen, SideStage smoothly snaps it right back into its exact stage layout."
            )
        }
    }

    // MARK: - Step 4: Preferences & Finish

    private var finishPreferencesStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Quick Workspace Setup")
                .font(.system(size: 16, weight: .semibold))

            VStack(spacing: 14) {
                HStack {
                    Toggle("Enable Right Stage", isOn: $settings.rightStageEnabled)
                        .fontWeight(.medium)
                    Spacer()
                    if settings.rightStageEnabled {
                        Text("Width: \(Int(round(settings.rightStageWidthFraction * 100)))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { settings.rightStageWidthFraction },
                                set: { settings.setStageWidthFraction($0, for: .right) }
                            ),
                            in: AppSettings.minStageWidthFraction...AppSettings.maxStageWidthFraction
                        )
                        .frame(width: 180)
                    }
                }

                Divider()

                HStack {
                    Toggle("Enable Left Stage", isOn: $settings.leftStageEnabled)
                        .fontWeight(.medium)
                        .onChange(of: settings.leftStageEnabled) { _, on in
                            if on && coordinator.stages(for: .left).isEmpty {
                                _ = coordinator.createEmptyStage(on: .left, activate: true)
                            }
                        }
                    Spacer()
                    if settings.leftStageEnabled {
                        Text("Width: \(Int(round(settings.leftStageWidthFraction * 100)))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { settings.leftStageWidthFraction },
                                set: { settings.setStageWidthFraction($0, for: .left) }
                            ),
                            in: AppSettings.minStageWidthFraction...(settings.isFullSplitScreenActive ? AppSettings.maxCoupledSplitStageWidthFraction : AppSettings.maxStageWidthFraction)
                        )
                        .frame(width: 180)
                    }
                }

                Divider()

                Toggle("Start SideStage Automatically When Mac Restarts", isOn: $settings.launchAtLogin)
                    .fontWeight(.medium)

                Divider()

                Picker("New Browser Windows", selection: $settings.newBrowserWindowBehavior) {
                    ForEach(NewBrowserWindowBehavior.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
            .padding(16)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            HStack(spacing: 8) {
                Image(systemName: "menubar.rectangle")
                    .foregroundStyle(Color.accentColor)
                Text("Tip: You can reopen this Guided Tour or adjust any setting anytime from the SideStage icon in your top Menu Bar or the sliders icon on your Stage Rail.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Bottom Navigation Footer

    private var bottomNavigationFooter: some View {
        HStack {
            if currentStep > 0 {
                Button("← Previous") {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        currentStep -= 1
                    }
                }
                .controlSize(.large)
            }

            Spacer()

            if currentStep < 3 {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        currentStep += 1
                        if currentStep == 2 {
                            coordinator.pulseHighlightRail()
                        }
                    }
                } label: {
                    Text(nextButtonTitle)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Button {
                    settings.hasCompletedOnboarding = true
                    PersistenceStore.shared.syncLaunchAtLogin(enabled: settings.launchAtLogin)
                    coordinator.persistWorkspaceStateImmediately()
                    coordinator.pulseHighlightRail()
                    onFinish()
                } label: {
                    Label("Finish & Start Using SideStage", systemImage: "checkmark.circle.fill")
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private var nextButtonTitle: String {
        switch currentStep {
        case 0:
            return permissions.hasAccessibility ? "Next: Screen Recording →" : "Skip for Now →"
        case 1:
            return permissions.hasScreenRecording ? "Next: How It Works →" : "Continue to Tour →"
        default:
            return "Next: Final Preferences →"
        }
    }

    // MARK: - Reusable Components

    private func liveStatusBanner(granted: Bool, grantedText: String, pendingText: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.seal.fill" : "clock.badge.exclamationmark")
                .font(.system(size: 18))
                .foregroundStyle(granted ? .green : .orange)
            Text(granted ? grantedText : pendingText)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? .green : .primary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background((granted ? Color.green : Color.orange).opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder((granted ? Color.green : Color.orange).opacity(0.45), lineWidth: 1)
        }
    }

    private func numberedInstruction(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 21, height: 21)
                .background(Color.accentColor, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bulletPoint(icon: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(body)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
