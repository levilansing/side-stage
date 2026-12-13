import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case stagesAndSplit
    case displaysAndMonitors
    case sidebarsAndEdge
    case motionAndPerformance
    case startupAndBrowsers
    case manageStages
    case permissionsAndTour

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stagesAndSplit: return "Stages & Split Screen"
        case .displaysAndMonitors: return "Displays & Monitors"
        case .sidebarsAndEdge: return "Sidebars & Edge Pop-Up"
        case .motionAndPerformance: return "Motion & Performance"
        case .startupAndBrowsers: return "Startup & Browsers"
        case .manageStages: return "Manage Stages"
        case .permissionsAndTour: return "Permissions & Tour"
        }
    }

    var icon: String {
        switch self {
        case .stagesAndSplit: return "rectangle.split.2x1"
        case .displaysAndMonitors: return "display.2"
        case .sidebarsAndEdge: return "sidebar.squares.right"
        case .motionAndPerformance: return "sparkles.tv"
        case .startupAndBrowsers: return "macwindow.on.rectangle"
        case .manageStages: return "pin.circle"
        case .permissionsAndTour: return "checkmark.shield"
        }
    }
}

public struct SettingsView: View {
    public var onOpenGuidedTour: (() -> Void)?

    @Bindable private var settings = StageCoordinator.shared.settings
    private let coordinator = StageCoordinator.shared
    private let permissions = PermissionsManager.shared

    @State private var selectedSection: SettingsSection = .stagesAndSplit

    public init(onOpenGuidedTour: (() -> Void)? = nil) {
        self.onOpenGuidedTour = onOpenGuidedTour
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Left Navigation Sidebar (eliminates overflowing TabView `>>` chevrons!)
            leftNavigationSidebar
                .frame(width: 215)

            Divider()

            // Right Detail Content Area
            VStack(spacing: 0) {
                if !permissions.allCorePermissionsGranted && selectedSection != .permissionsAndTour {
                    elevatedGlobalPermissionsBanner
                        .padding(.horizontal, 18)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
                }

                Group {
                    switch selectedSection {
                    case .stagesAndSplit:
                        stagesAndSplitPane
                    case .displaysAndMonitors:
                        displaysAndMonitorsPane
                    case .sidebarsAndEdge:
                        sidebarsAndEdgePane
                    case .motionAndPerformance:
                        motionAndPerformancePane
                    case .startupAndBrowsers:
                        startupAndBrowsersPane
                    case .manageStages:
                        manageStagesPane
                    case .permissionsAndTour:
                        permissionsAndTourPane
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 720, idealWidth: 780, maxWidth: .infinity, minHeight: 480, idealHeight: 560, maxHeight: .infinity)
    }

    // MARK: - Left Sidebar

    private var leftNavigationSidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                StageBrandGlyph(size: 26, isActive: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("SideStage")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                    Text("Window Manager")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ForEach(SettingsSection.allCases) { section in
                let isSelected = (selectedSection == section)
                let showAlertDot = (section == .permissionsAndTour && !permissions.allCorePermissionsGranted)

                Button {
                    selectedSection = section
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: section.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : (showAlertDot ? .orange : Color.accentColor))
                            .frame(width: 20)

                        Text(section.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .lineLimit(1)

                        Spacer()

                        if showAlertDot {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(isSelected ? .white : .orange)
                        } else if section == .manageStages {
                            Text("\(coordinator.stages.count)")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(isSelected ? Color.white.opacity(0.2) : Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(
                        isSelected ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
            }

            Spacer()

            if !permissions.allCorePermissionsGranted {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Permissions Needed", systemImage: "exclamationmark.shield.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.orange)
                    Text(!permissions.hasAccessibility ? "Grant Accessibility to resize & snap stage windows." : "Grant Screen Recording for live stage previews.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.orange.opacity(0.45), lineWidth: 1)
                }
                .padding(12)
                .onTapGesture {
                    selectedSection = .permissionsAndTour
                }
            }
        }
        .background(.quaternary.opacity(0.22))
    }

    // MARK: - Persistent Missing-Permission Alert Banner

    private var elevatedGlobalPermissionsBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(!permissions.hasAccessibility
                     ? "Accessibility Permission Missing — Stage window resizing is paused"
                     : "Screen Recording Permission Missing — Live thumbnails are paused")
                    .font(.system(size: 12, weight: .bold))
                Text("Click Fix Permissions to grant access in macOS System Settings.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Fix Permissions") {
                selectedSection = .permissionsAndTour
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.orange.opacity(0.55), lineWidth: 1)
        }
    }

    // MARK: - 1. Stages & Split Screen Pane

    private var stagesAndSplitPane: some View {
        Form {
            Section("Enabled Stage Sides") {
                Toggle("Enable Right Stage", isOn: $settings.rightStageEnabled)

                Toggle("Enable Left Stage", isOn: $settings.leftStageEnabled)
                    .onChange(of: settings.leftStageEnabled) { _, enabled in
                        if enabled && coordinator.stages(for: .left).isEmpty {
                            _ = coordinator.createEmptyStage(on: .left, activate: true)
                        }
                    }
            }

            if settings.leftStageEnabled && settings.rightStageEnabled {
                Section("Dual-Stage Widths & Overlap") {
                    Toggle("Link Left & Right as Split Screen (Share Center Divider)", isOn: $settings.coupleDualStageWidths)

                    if settings.coupleDualStageWidths {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Left Stage: \(Int(round(settings.leftStageWidthFraction * 100)))%")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                Spacer()
                                Text("Right Stage: \(Int(round(settings.rightStageWidthFraction * 100)))%")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            }
                            Slider(
                                value: Binding(
                                    get: { settings.leftStageWidthFraction },
                                    set: { settings.setStageWidthFraction($0, for: .left) }
                                ),
                                in: AppSettings.minStageWidthFraction...AppSettings.maxCoupledSplitStageWidthFraction
                            )
                            Text("Tip: Drag the vertical divider handle between your Left and Right stages anytime.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        stageWidthSliderRow(title: "Left Stage Width", side: .left)
                        stageWidthSliderRow(title: "Right Stage Width", side: .right)
                        Text("Tip: Each stage can expand up to 100% and overlap — clicking or switching a stage brings it cleanly to the front.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if settings.rightStageEnabled {
                Section("Right Stage Width") {
                    stageWidthSliderRow(title: "Right Stage Width", side: .right)
                }
            } else if settings.leftStageEnabled {
                Section("Left Stage Width") {
                    stageWidthSliderRow(title: "Left Stage Width", side: .left)
                }
            }

            Section("Edge-to-Edge Window Spacing") {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Gap Between Split Windows")
                        Text("0 pt places split windows touching edge-to-edge (resize handle still works!)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Slider(value: $settings.windowGap, in: 0...20, step: 1)
                        .frame(width: 150)
                    Text("\(Int(settings.windowGap)) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Stage Outer Screen Margin")
                        Text("0 pt spans windows flush from top of monitor to bottom")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Slider(value: $settings.stageOuterMargin, in: 0...20, step: 1)
                        .frame(width: 150)
                    Text("\(Int(settings.stageOuterMargin)) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func stageWidthSliderRow(title: String, side: StageSide) -> some View {
        HStack {
            Text(title)
            Slider(
                value: Binding(
                    get: { settings.stageWidthFraction(for: side) },
                    set: { settings.setStageWidthFraction($0, for: side) }
                ),
                in: AppSettings.minStageWidthFraction...AppSettings.maxStageWidthFraction
            )
            Text("\(Int(round(settings.stageWidthFraction(for: side) * 100)))%")
                .monospacedDigit()
                .frame(width: 46, alignment: .trailing)
        }
    }

    // MARK: - 1B. Displays & Monitors Pane

    private var displaysAndMonitorsPane: some View {
        let connectedByID = Dictionary(
            uniqueKeysWithValues: coordinator.connectedMonitors.map { ($0.displayID, $0) }
        )

        return Form {
            Section("Per-Monitor SideStage Control") {
                if settings.monitorProfiles.isEmpty {
                    Text("No monitors detected yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.monitorProfiles) { profile in
                        let live = connectedByID[profile.displayID]
                        let isConnected = (live != nil)
                        let isActiveManaged = (coordinator.activeManagedDisplayID == profile.displayID)

                        HStack(spacing: 12) {
                            Image(systemName: profile.isBuiltIn ? "laptopcomputer" : "display")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(isActiveManaged ? Color.accentColor : .secondary)
                                .frame(width: 26)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(live?.displayName ?? profile.displayName)
                                        .font(.system(size: 13, weight: .semibold))
                                    if isActiveManaged {
                                        Text("Active")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Color.accentColor, in: Capsule())
                                    } else if isConnected {
                                        Text("Connected")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                    } else {
                                        Text(profile.isBuiltIn ? "Lid Closed" : "Disconnected")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(.quaternary, in: Capsule())
                                    }
                                }

                                let detailText: String = {
                                    let res = live?.resolutionSummary
                                    let sides: String = {
                                        switch (profile.leftStageEnabled, profile.rightStageEnabled) {
                                        case (true, true): return "Dual Stage (\(Int(round(profile.leftStageWidthFraction * 100)))% / \(Int(round(profile.rightStageWidthFraction * 100)))%)"
                                        case (true, false): return "Left Stage (\(Int(round(profile.leftStageWidthFraction * 100)))%)"
                                        case (false, true): return "Right Stage (\(Int(round(profile.rightStageWidthFraction * 100)))%)"
                                        case (false, false): return "No Stage Sides Enabled"
                                        }
                                    }()
                                    if let res {
                                        return profile.isEnabled ? "\(res) · \(sides)" : "\(res) · SideStage Off"
                                    }
                                    return profile.isEnabled ? sides : "SideStage Off"
                                }()

                                Text(detailText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { profile.isEnabled },
                                    set: { newValue in
                                        coordinator.setSideStageEnabled(
                                            newValue,
                                            forDisplayID: profile.displayID,
                                            displayName: live?.displayName ?? profile.displayName,
                                            isBuiltIn: profile.isBuiltIn
                                        )
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                        .padding(.vertical, 3)
                    }
                }

                Text("Each enabled monitor remembers its own stage sides, split balance, and sidebar widths. Turning SideStage off for your MacBook display leaves your MacBook completely unmanaged while preserving all saved stages for when you reconnect your external monitor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("When Switching to a Disabled Monitor") {
                Picker("Window Reorganization", selection: $settings.disabledMonitorWindowBehavior) {
                    ForEach(DisabledMonitorWindowBehavior.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Text(settings.disabledMonitorWindowBehavior.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            coordinator.refreshConnectedMonitorsAndEvaluateActiveProfile(reorganizeOnChange: false)
        }
    }

    // MARK: - 2. Sidebars & Edge Pop-Up Pane

    private var sidebarsAndEdgePane: some View {
        Form {
            Section("Auto-Hide & Screen-Edge Pop-Up") {
                Toggle("Pop Up Hidden Sidebar When Pushing Cursor Against Screen Edge", isOn: $settings.edgePushPopUpEnabled)
                Text("When a sidebar is hidden, touching/pushing the left or right screen edge pops it up as a floating overlay without resizing your stage windows. Clicking & dragging inward from the edge docks it permanently.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settings.rightStageEnabled {
                    Toggle("Hide Right Sidebar by Default (Auto-Hide Mode)", isOn: $settings.rightRailCollapsed)
                }
                if settings.leftStageEnabled {
                    Toggle("Hide Left Sidebar by Default (Auto-Hide Mode)", isOn: $settings.leftRailCollapsed)
                }
            }

            Section("Independent Sidebar Widths") {
                HStack {
                    Text("Right Sidebar Width")
                    Slider(
                        value: $settings.rightThumbnailWidth,
                        in: AppSettings.minThumbnailWidth...AppSettings.maxThumbnailWidth
                    )
                    Text("\(Int(round(settings.rightThumbnailWidth))) pt")
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }

                HStack {
                    Text("Left Sidebar Width")
                    Slider(
                        value: $settings.leftThumbnailWidth,
                        in: AppSettings.minThumbnailWidth...AppSettings.maxThumbnailWidth
                    )
                    Text("\(Int(round(settings.leftThumbnailWidth))) pt")
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
            }

            Section("Thumbnail Cards") {
                Toggle("Hide Thumbnail Headers", isOn: $settings.hideThumbnailHeaders)
                Text("Hides the title bar above stage thumbnails and moves the Pin and Close buttons onto a hover-only overlay over the thumbnail.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("When Sidebar Is Docked Open") {
                Picker("Sidebar Placement", selection: $settings.railLayoutMode) {
                    ForEach(RailLayoutMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 3. Motion & Performance Pane

    private var motionAndPerformancePane: some View {
        Form {
            Section("Live Background Stage Thumbnails") {
                Picker("Thumbnail Update Speed", selection: $settings.thumbnailUpdateMode) {
                    ForEach(ThumbnailUpdateMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Text("Real-Time Live uses GPU damage-driven ScreenCaptureKit streams — incoming chat messages update immediately while consuming near-zero CPU when windows are idle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Stage Switching & Browser Resize Transitions") {
                Picker("Transition Feel", selection: $settings.animationProfile) {
                    ForEach(AnimationProfile.allCases) { profile in
                        Text(profile.title).tag(profile)
                    }
                }

                Toggle("Smooth Virtual-Window Crossfade on Resize", isOn: $settings.browserSmoothCrossfade)
                Text("Resizes browser/app windows once off-stage while crossfading Before & After snapshots so apps never jitter frame-by-frame.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 4. Startup & Browsers Pane

    private var startupAndBrowsersPane: some View {
        Form {
            Section("Login & Dock") {
                Toggle("Automatically Start SideStage When Mac Restarts", isOn: $settings.launchAtLogin)
                Toggle("Keep SideStage Icon Visible in Dock", isOn: $settings.showDockIconAlways)

                Picker("Pinned Stages at Startup", selection: $settings.startupRestoreBehavior) {
                    ForEach(StartupRestoreBehavior.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
            }

            Section("New Browser Windows") {
                Picker("When Creating a New Browser Window", selection: $settings.newBrowserWindowBehavior) {
                    ForEach(NewBrowserWindowBehavior.allCases) { opt in
                        Text(opt.title).tag(opt)
                    }
                }
                Text("New non-browser windows always open normally unless you drop them into the centered Stage Square or Sidebar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Workspace Recovery") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Restore All Pinned Stages Now")
                            .fontWeight(.medium)
                        Text("Launches any missing pinned apps & restores browser windows into their stages.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore Pinned") {
                        Task { await coordinator.restoreAllMissingPinnedStages() }
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rescue Off-Screen Windows")
                            .fontWeight(.medium)
                        Text("Snap recognized off-screen windows into their stages and center any unrecognized lost windows.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Rescue Windows") {
                        _ = coordinator.reconcileLiveWindowsAndRestoreSlots(initialLaunch: false)
                        coordinator.rescueStrandedOffScreenWindows()
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unpark All Inactive Windows")
                            .fontWeight(.medium)
                        Text("Brings every inactive staged window back onto your visible desktop.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Unpark Windows") {
                        coordinator.emergencyResetAllWindowsToDesktop()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 5. Manage Stages Pane

    private var manageStagesPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Stages (\(coordinator.stages.count))")
                    .font(.headline)
                Spacer()
                Button {
                    _ = coordinator.createEmptyStage(on: .right, activate: true)
                } label: {
                    Label("New Right Stage", systemImage: "plus")
                }
                Button {
                    _ = coordinator.createEmptyStage(on: .left, activate: true)
                } label: {
                    Label("New Left Stage", systemImage: "plus")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)

            if !coordinator.pinnedWindowsBySide.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Pinned Across All Stages")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 18)

                    ForEach(StageSide.allCases) { side in
                        if let pin = coordinator.pinnedWindowsBySide[side] {
                            HStack(spacing: 10) {
                                Image(systemName: "pin.fill")
                                    .foregroundStyle(.orange)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(pin.slot.fingerprint.appName) (\(side.displayName) · \(pin.edge.displayName))")
                                        .fontWeight(.semibold)
                                    Text(pin.slot.fingerprint.windowTitle.isEmpty ? "Stays visible across all stages" : pin.slot.fingerprint.windowTitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Unpin") {
                                    coordinator.unpinCrossStageWindow(for: side)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 6)
                        }
                    }
                }
            }

            if coordinator.stages.isEmpty {
                ContentUnavailableView(
                    "No Stages Open",
                    systemImage: "squares.below.rectangle",
                    description: Text("Drag any window into the centered drop square or click New Stage above.")
                )
            } else {
                List {
                    ForEach(coordinator.stages) { stage in
                        HStack(spacing: 12) {
                            Image(systemName: stage.isPinned ? "pin.fill" : "rectangle.on.rectangle")
                                .foregroundStyle(stage.isPinned ? .orange : .secondary)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(stage.displayTitle)
                                        .fontWeight(.semibold)
                                    Text(stage.side.shortName)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(.quaternary, in: Capsule())
                                }
                                Text(stage.subtitleSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if !stage.missingSlots.isEmpty {
                                Button("Launch Apps") {
                                    Task { await coordinator.restoreMissingWindows(in: stage.id) }
                                }
                                .controlSize(.small)
                            }

                            Button(stage.isPinned ? "Unpin" : "Pin") {
                                coordinator.togglePin(stageID: stage.id)
                            }
                            .controlSize(.small)

                            Button(role: .destructive) {
                                coordinator.dissolveStage(stageID: stage.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    // MARK: - 6. Permissions & Guided Tour Pane

    private var permissionsAndTourPane: some View {
        Form {
            Section("macOS Privacy & Window Permissions") {
                permissionRow(
                    title: "Accessibility",
                    subtitle: "Required to resize & snap stage windows, balance split-screen widths, and auto-reflow manually resized windows.",
                    granted: permissions.hasAccessibility,
                    buttonTitle: "Grant Accessibility"
                ) {
                    permissions.requestAccessibility()
                }

                permissionRow(
                    title: "Screen Recording",
                    subtitle: "Required for live-updating stage thumbnails and flicker-free stage switch & browser crossfade animations.",
                    granted: permissions.hasScreenRecording,
                    buttonTitle: "Grant Screen Recording"
                ) {
                    permissions.requestScreenRecording()
                }
            }

            Section("Troubleshooting & Interactive Walkthrough") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Interactive Guided Tour")
                            .fontWeight(.medium)
                        Text("Walk step-by-step through permissions, centered square drop layouts, and edge pop-up.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Guided Tour…") {
                        onOpenGuidedTour?()
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reveal SideStage.app in Finder")
                            .fontWeight(.medium)
                        Text("Drag SideStage.app directly into System Settings if it doesn't appear automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reveal in Finder") {
                        permissions.revealAppBundleInFinder()
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Relaunch SideStage")
                            .fontWeight(.medium)
                        Text("Required by macOS once after toggling Screen Recording ON.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Relaunch Now") {
                        permissions.relaunchApplication()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 21))
                .foregroundStyle(granted ? .green : .orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fontWeight(.semibold)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if granted {
                Text("Granted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.green.opacity(0.14), in: Capsule())
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}
