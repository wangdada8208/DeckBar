#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
import Observation
import SwiftUI

@MainActor
protocol ClamshellAuthGuidePresenting: AnyObject {
    func present(
        initialStatus: ClamshellHelperStatus,
        initialRuntimeHealth: ClamshellHelperRuntimeHealth,
        diagnosticMessage: String?,
        bundlePath: String
    )
    func dismiss()
}

extension ClamshellAuthGuidePresenting {
    func present(
        initialStatus: ClamshellHelperStatus,
        diagnosticMessage: String?,
        bundlePath: String
    ) {
        present(
            initialStatus: initialStatus,
            initialRuntimeHealth: .notApplicable,
            diagnosticMessage: diagnosticMessage,
            bundlePath: bundlePath
        )
    }
}

@MainActor @Observable
final class ClamshellAuthGuideState {
    var status: ClamshellHelperStatus
    var runtimeHealth: ClamshellHelperRuntimeHealth
    var diagnosticMessage: String?
    var locationBlockerMessage: String?
    var isChecking = false
    var isPresented = false

    var isReady: Bool {
        status == .ready && runtimeHealth == .healthy
    }

    var isApprovedAwaitingRuntime: Bool {
        status == .ready && !isReady
    }

    init(
        status: ClamshellHelperStatus = .notInstalled,
        runtimeHealth: ClamshellHelperRuntimeHealth = .notApplicable,
        diagnosticMessage: String? = nil,
        locationBlockerMessage: String? = nil
    ) {
        self.status = status
        self.runtimeHealth = runtimeHealth
        self.diagnosticMessage = diagnosticMessage
        self.locationBlockerMessage = locationBlockerMessage
    }
}

@MainActor
final class ClamshellAuthGuideController: NSObject, ClamshellAuthGuidePresenting, NSWindowDelegate {
    private static let systemSettingsBundleIdentifier = "com.apple.systempreferences"

    let state = ClamshellAuthGuideState()

    private let checkStatus: @MainActor () async -> ClamshellAuthGuideCheckResult
    private let manualRetryCheckStatus: (@MainActor () async -> ClamshellAuthGuideCheckResult)?
    private let openSystemSettings: @MainActor () -> Void
    private let onReadyDetected: @MainActor () -> Void
    private let pollInterval: Duration
    private let readyAutoDismissDelay: Duration
    private let repositionDelay: Duration
    private let enablesPanelWindow: Bool
    private let settingsWindowFrameProvider: @MainActor () -> ClamshellGuideRect?
    private let visibleScreenFrameProvider: @MainActor (ClamshellGuideRect?) -> ClamshellGuideRect

    private var panel: NSPanel?
    private var hostingController: NSHostingController<ClamshellAuthGuideView>?
    private var currentPanelWidth: CGFloat = ClamshellAuthGuideView.panelWidth
    private var currentMaxPanelHeight: CGFloat?
    private var currentPresentationMode: ClamshellGuidePresentationMode = .full
    private var canCollapseToRail = false
    private var sessionToken: UInt64 = 0
    private var repositionToken: UInt64 = 0
    private var initialDiagnosticMessage: String?
    private var pollTask: Task<Void, Never>?
    private var autoDismissTask: Task<Void, Never>?
    private var repositionTask: Task<Void, Never>?
    private var isCheckingInFlight = false
    private var placementTracker = ClamshellGuidePlacementTracker()
    private var isProgrammaticMove = false

    var hasActivePollingTask: Bool { pollTask != nil }
    var hasActiveAutoDismissTask: Bool { autoDismissTask != nil }
    var hasActiveRepositionTask: Bool { repositionTask != nil }
    var presentationMode: ClamshellGuidePresentationMode { currentPresentationMode }
    var isRailCollapsible: Bool { canCollapseToRail }
    var currentPanelFrame: ClamshellGuideRect? {
        guard let frame = panel?.frame else { return nil }
        return ClamshellGuideRect(
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height)
        )
    }

    init(
        checkStatus: @escaping @MainActor () async -> ClamshellAuthGuideCheckResult,
        manualRetryCheckStatus: (@MainActor () async -> ClamshellAuthGuideCheckResult)? = nil,
        openSystemSettings: @escaping @MainActor () -> Void,
        onReadyDetected: @escaping @MainActor () -> Void,
        pollInterval: Duration = .milliseconds(1500),
        readyAutoDismissDelay: Duration = .milliseconds(2200),
        repositionDelay: Duration = .milliseconds(700),
        enablesPanelWindow: Bool = true,
        settingsWindowFrameProvider: (@MainActor () -> ClamshellGuideRect?)? = nil,
        visibleScreenFrameProvider: (@MainActor (ClamshellGuideRect?) -> ClamshellGuideRect)? = nil
    ) {
        self.checkStatus = checkStatus
        self.manualRetryCheckStatus = manualRetryCheckStatus
        self.openSystemSettings = openSystemSettings
        self.onReadyDetected = onReadyDetected
        self.pollInterval = pollInterval
        self.readyAutoDismissDelay = readyAutoDismissDelay
        self.repositionDelay = repositionDelay
        self.enablesPanelWindow = enablesPanelWindow
        self.settingsWindowFrameProvider = settingsWindowFrameProvider ?? { Self.defaultSettingsWindowFrame() }
        self.visibleScreenFrameProvider = visibleScreenFrameProvider ?? { Self.defaultVisibleScreenFrame(for: $0) }
        super.init()
    }

    func present(
        initialStatus: ClamshellHelperStatus,
        initialRuntimeHealth: ClamshellHelperRuntimeHealth,
        diagnosticMessage: String?,
        bundlePath: String
    ) {
        cancelScheduledTasks()
        sessionToken &+= 1
        let token = sessionToken
        placementTracker.resetForNewSession()
        initialDiagnosticMessage = diagnosticMessage

        state.status = initialStatus
        state.runtimeHealth = initialRuntimeHealth
        state.diagnosticMessage = diagnosticMessage
        state.locationBlockerMessage = ClamshellGuideDiagnostics.installLocationBlocker(bundlePath: bundlePath)
        state.isChecking = false
        state.isPresented = true

        if enablesPanelWindow {
            showPanel(reposition: true)
        }

        if state.isReady {
            handleReadyDetected(token: token)
            return
        }

        if enablesPanelWindow {
            scheduleReposition(token: token, forceFirstPass: false)
        }

        pollTask = Task { @MainActor [weak self] in
            if initialStatus == .ready && initialRuntimeHealth == .notApplicable {
                guard let self, !Task.isCancelled, self.sessionToken == token, !self.state.isReady else { return }
                await self.performStatusCheck(token: token)
            }
            while !Task.isCancelled {
                guard let self, self.sessionToken == token, !self.state.isReady else { return }
                try? await Task.sleep(for: self.pollInterval)
                guard !Task.isCancelled, self.sessionToken == token, !self.state.isReady else { return }
                await self.performStatusCheck(token: token)
            }
        }
    }

    func retryNow() {
        let token = sessionToken
        guard state.isPresented, !state.isReady else { return }
        Task { @MainActor [weak self] in
            await self?.performStatusCheck(token: token, isManualRetry: true)
        }
    }

    func reopenSettings() {
        openSystemSettings()
        guard enablesPanelWindow, state.isPresented, !state.isReady, !placementTracker.userDidDrag else { return }
        let settingsFrame = settingsWindowFrameProvider()
        let visibleFrame = visibleScreenFrameProvider(settingsFrame)
        if placementTracker.shouldReposition(
            settingsWindowFrame: settingsFrame,
            visibleScreenFrame: visibleFrame,
            force: settingsFrame != nil
        ) {
            positionPanel(settingsFrame: settingsFrame, visibleFrame: visibleFrame)
        }
        scheduleReposition(token: sessionToken, forceFirstPass: true)
    }

    func toggleRailExpanded() {
        guard enablesPanelWindow, state.isPresented else { return }
        placementTracker.setRailExpanded(!placementTracker.isRailExpanded)
        let settingsFrame = settingsWindowFrameProvider()
        let visibleFrame = visibleScreenFrameProvider(settingsFrame)
        if !placementTracker.userDidDrag {
            positionPanel(settingsFrame: settingsFrame, visibleFrame: visibleFrame)
        } else {
            applyExpandedStateInPlace(settingsFrame: settingsFrame, visibleFrame: visibleFrame)
        }
    }

    func dismiss() {
        sessionToken &+= 1
        cancelScheduledTasks()
        state.isPresented = false
        state.isChecking = false
        panel?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        dismiss()
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticMove else { return }
        placementTracker.recordUserDrag()
        repositionToken &+= 1
        repositionTask?.cancel()
        repositionTask = nil
    }

    private func scheduleReposition(token: UInt64, forceFirstPass: Bool) {
        repositionToken &+= 1
        let localToken = repositionToken
        repositionTask?.cancel()
        repositionTask = nil
        guard enablesPanelWindow, state.isPresented, !state.isReady, !placementTracker.userDidDrag else { return }
        repositionTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.sessionToken == token, self.repositionToken == localToken {
                    self.repositionTask = nil
                }
            }
            for attempt in 0..<3 {
                let delay = self?.repositionDelay ?? .milliseconds(700)
                try? await Task.sleep(for: delay)
                guard let self,
                      !Task.isCancelled,
                      self.sessionToken == token,
                      self.repositionToken == localToken,
                      self.state.isPresented,
                      !self.state.isReady,
                      !self.placementTracker.userDidDrag else {
                    return
                }
                let settingsFrame = self.settingsWindowFrameProvider()
                let visibleFrame = self.visibleScreenFrameProvider(settingsFrame)
                if self.placementTracker.shouldReposition(
                    settingsWindowFrame: settingsFrame,
                    visibleScreenFrame: visibleFrame,
                    force: forceFirstPass && attempt == 0
                ) {
                    self.positionPanel(settingsFrame: settingsFrame, visibleFrame: visibleFrame)
                }
                if settingsFrame != nil {
                    return
                }
            }
        }
    }

    private func performStatusCheck(token: UInt64, isManualRetry: Bool = false) async {
        guard sessionToken == token, state.isPresented, !state.isReady, !isCheckingInFlight else { return }
        isCheckingInFlight = true
        state.isChecking = true
        defer {
            if sessionToken == token {
                state.isChecking = false
            }
            isCheckingInFlight = false
        }

        let result = isManualRetry ? await (manualRetryCheckStatus ?? checkStatus)() : await checkStatus()
        guard sessionToken == token, state.isPresented else { return }
        state.status = result.registrationStatus
        state.runtimeHealth = result.runtimeHealth
        if result.isReady {
            handleReadyDetected(token: token)
        } else {
            if result.isApprovedAwaitingRuntime {
                state.diagnosticMessage = result.diagnosticMessage
            } else if let diagnostic = result.diagnosticMessage {
                state.diagnosticMessage = diagnostic
            } else {
                state.diagnosticMessage = initialDiagnosticMessage
            }
            if enablesPanelWindow {
                syncPanelPlacementAfterStatusCheck()
            }
        }
    }

    private func syncPanelPlacementAfterStatusCheck() {
        let settingsFrame = settingsWindowFrameProvider()
        let visibleFrame = visibleScreenFrameProvider(settingsFrame)
        if placementTracker.shouldReposition(
            settingsWindowFrame: settingsFrame,
            visibleScreenFrame: visibleFrame
        ) {
            positionPanel(settingsFrame: settingsFrame, visibleFrame: visibleFrame)
        } else {
            updatePanelSize(preserveTopEdge: true, settingsFrame: settingsFrame, visibleFrame: visibleFrame)
        }
    }

    private func handleReadyDetected(token: UInt64) {
        pollTask?.cancel()
        pollTask = nil
        repositionToken &+= 1
        repositionTask?.cancel()
        repositionTask = nil
        state.diagnosticMessage = nil
        state.status = .ready
        state.runtimeHealth = .healthy
        onReadyDetected()

        if enablesPanelWindow {
            updatePanelSize(preserveTopEdge: true)
        }

        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.readyAutoDismissDelay ?? .milliseconds(2200))
            guard let self, !Task.isCancelled, self.sessionToken == token else { return }
            self.autoDismissTask = nil
            self.dismiss()
        }
    }

    private func cancelScheduledTasks() {
        pollTask?.cancel()
        pollTask = nil
        autoDismissTask?.cancel()
        autoDismissTask = nil
        repositionToken &+= 1
        repositionTask?.cancel()
        repositionTask = nil
    }

    private func makeRootView(
        panelWidth: CGFloat,
        maxPanelHeight: CGFloat?,
        presentationMode: ClamshellGuidePresentationMode,
        canCollapseToRail: Bool
    ) -> ClamshellAuthGuideView {
        ClamshellAuthGuideView(
            state: state,
            panelWidth: panelWidth,
            maxPanelHeight: maxPanelHeight,
            presentationMode: presentationMode,
            canCollapseToRail: canCollapseToRail,
            onOpenSettings: { [weak self] in self?.reopenSettings() },
            onRetry: { [weak self] in self?.retryNow() },
            onDismiss: { [weak self] in self?.dismiss() },
            onToggleRailExpanded: { [weak self] in self?.toggleRailExpanded() }
        )
    }

    private func applyRootViewIfNeeded(
        width: CGFloat,
        maxPanelHeight: CGFloat?,
        presentationMode: ClamshellGuidePresentationMode,
        canCollapseToRail: Bool
    ) {
        let widthChanged = abs(currentPanelWidth - width) > 0.5
        let heightChanged: Bool
        switch (currentMaxPanelHeight, maxPanelHeight) {
        case (nil, nil):
            heightChanged = false
        case (let old?, let new?):
            heightChanged = abs(old - new) > 0.5
        default:
            heightChanged = true
        }
        let modeChanged = currentPresentationMode != presentationMode
        let collapseChanged = self.canCollapseToRail != canCollapseToRail
        guard widthChanged || heightChanged || modeChanged || collapseChanged else { return }
        currentPanelWidth = width
        currentMaxPanelHeight = maxPanelHeight
        currentPresentationMode = presentationMode
        self.canCollapseToRail = canCollapseToRail
        hostingController?.rootView = makeRootView(
            panelWidth: width,
            maxPanelHeight: maxPanelHeight,
            presentationMode: presentationMode,
            canCollapseToRail: canCollapseToRail
        )
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let rootView = makeRootView(
            panelWidth: currentPanelWidth,
            maxPanelHeight: currentMaxPanelHeight,
            presentationMode: currentPresentationMode,
            canCollapseToRail: canCollapseToRail
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        hostingController = hosting

        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: ClamshellAuthGuideView.panelWidth, height: 320),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.standardWindowButton(.closeButton)?.isHidden = true
        newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        newPanel.standardWindowButton(.zoomButton)?.isHidden = true
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.becomesKeyOnlyIfNeeded = true
        newPanel.hidesOnDeactivate = false
        newPanel.isMovableByWindowBackground = true
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isReleasedWhenClosed = false
        newPanel.delegate = self
        newPanel.contentViewController = hosting
        panel = newPanel
        return newPanel
    }

    private func showPanel(reposition: Bool) {
        let panel = ensurePanel()
        if reposition {
            positionPanel()
        } else {
            updatePanelSize(preserveTopEdge: true)
        }
        panel.orderFrontRegardless()
    }

    private func measuredPanelSize(
        width: CGFloat,
        presentationMode: ClamshellGuidePresentationMode,
        canCollapseToRail: Bool
    ) -> ClamshellGuideSize {
        let minHeight: Double = presentationMode == .compactRail ? 120 : 180
        guard let hosting = hostingController else {
            return ClamshellGuideSize(width: Double(width), height: presentationMode == .compactRail ? ClamshellGuideWindowLayout.defaultCompactRailHeight : 320)
        }
        applyRootViewIfNeeded(
            width: width,
            maxPanelHeight: nil,
            presentationMode: presentationMode,
            canCollapseToRail: canCollapseToRail
        )
        hosting.view.frame.size.width = width
        hosting.view.layoutSubtreeIfNeeded()
        let fittedHeight = ceil(Double(hosting.view.fittingSize.height))
        return ClamshellGuideSize(width: Double(width), height: max(minHeight, fittedHeight))
    }

    private func updatePanelSize(
        preserveTopEdge: Bool,
        settingsFrame providedSettingsFrame: ClamshellGuideRect? = nil,
        visibleFrame providedVisibleFrame: ClamshellGuideRect? = nil
    ) {
        guard let panel else { return }
        let settingsFrame = providedSettingsFrame ?? settingsWindowFrameProvider()
        let visibleFrame = providedVisibleFrame ?? visibleScreenFrameProvider(settingsFrame)
        let naturalSize = measuredPanelSize(
            width: currentPanelWidth,
            presentationMode: currentPresentationMode,
            canCollapseToRail: canCollapseToRail
        )
        let minHeight: Double = currentPresentationMode == .compactRail ? 120 : 180
        let maxAllowedHeight = max(minHeight, visibleFrame.height - 32)
        let finalHeight = min(naturalSize.height, maxAllowedHeight)
        let constrainedHeight: CGFloat? = ClamshellGuideWindowLayout.shouldScrollBody(
            naturalHeight: naturalSize.height,
            frameHeight: finalHeight
        ) ? CGFloat(finalHeight) : nil
        applyRootViewIfNeeded(
            width: currentPanelWidth,
            maxPanelHeight: constrainedHeight,
            presentationMode: currentPresentationMode,
            canCollapseToRail: canCollapseToRail
        )
        let previousFrame = panel.frame
        let proposedY = preserveTopEdge ? previousFrame.maxY - CGFloat(finalHeight) : previousFrame.origin.y
        let minY = CGFloat(visibleFrame.minY + 16)
        let maxY = max(minY, CGFloat(visibleFrame.maxY - 16 - finalHeight))
        let nextY = min(maxY, max(minY, proposedY))
        let targetFrame = NSRect(
            x: previousFrame.origin.x,
            y: nextY,
            width: CGFloat(naturalSize.width),
            height: CGFloat(finalHeight)
        )
        isProgrammaticMove = true
        panel.setFrame(targetFrame, display: true)
        isProgrammaticMove = false
    }

    private func applyExpandedStateInPlace(
        settingsFrame: ClamshellGuideRect?,
        visibleFrame: ClamshellGuideRect
    ) {
        guard let panel else { return }
        let defaultWidth = ClamshellAuthGuideView.panelWidth
        let initialFullSize = measuredPanelSize(
            width: defaultWidth,
            presentationMode: .full,
            canCollapseToRail: false
        )
        let naturalPlacement = ClamshellGuideWindowLayout.placement(
            panelSize: initialFullSize,
            railHeight: ClamshellGuideWindowLayout.defaultCompactRailHeight,
            visibleFrame: visibleFrame,
            settingsWindowFrame: settingsFrame,
            preferExpandedWhenCompact: false
        )
        let targetMode: ClamshellGuidePresentationMode
        let targetCollapsible: Bool
        let targetWidth: CGFloat
        if naturalPlacement.mode == .compactRail && !placementTracker.isRailExpanded {
            targetMode = .compactRail
            targetCollapsible = false
            targetWidth = CGFloat(min(ClamshellGuideWindowLayout.compactRailWidth, max(1, visibleFrame.width)))
        } else {
            targetMode = .full
            targetCollapsible = naturalPlacement.mode == .compactRail
            targetWidth = CGFloat(min(Double(defaultWidth), max(1, visibleFrame.width - 32)))
        }
        let targetSize = measuredPanelSize(
            width: targetWidth,
            presentationMode: targetMode,
            canCollapseToRail: targetCollapsible
        )
        let minHeight: Double = targetMode == .compactRail ? 120 : 180
        let maxAllowedHeight = max(minHeight, visibleFrame.height - 32)
        let finalHeight = min(targetSize.height, maxAllowedHeight)
        let constrainedHeight: CGFloat? = ClamshellGuideWindowLayout.shouldScrollBody(
            naturalHeight: targetSize.height,
            frameHeight: finalHeight
        ) ? CGFloat(finalHeight) : nil
        applyRootViewIfNeeded(
            width: targetWidth,
            maxPanelHeight: constrainedHeight,
            presentationMode: targetMode,
            canCollapseToRail: targetCollapsible
        )
        let previousFrame = panel.frame
        let minX = CGFloat(visibleFrame.minX)
        let maxX = max(minX, CGFloat(visibleFrame.maxX - Double(targetWidth)))
        let nextX = min(maxX, max(minX, previousFrame.origin.x))
        let minY = CGFloat(visibleFrame.minY + 16)
        let maxY = max(minY, CGFloat(visibleFrame.maxY - 16 - finalHeight))
        let nextY = min(maxY, max(minY, previousFrame.maxY - CGFloat(finalHeight)))
        isProgrammaticMove = true
        panel.setFrame(
            NSRect(x: nextX, y: nextY, width: targetWidth, height: CGFloat(finalHeight)),
            display: true
        )
        isProgrammaticMove = false
    }

    private func positionPanel() {
        let settingsFrame = settingsWindowFrameProvider()
        let visibleFrame = visibleScreenFrameProvider(settingsFrame)
        positionPanel(settingsFrame: settingsFrame, visibleFrame: visibleFrame)
    }

    private func positionPanel(settingsFrame: ClamshellGuideRect?, visibleFrame: ClamshellGuideRect) {
        guard let panel else { return }
        let defaultWidth = ClamshellAuthGuideView.panelWidth
        let initialFullSize = measuredPanelSize(
            width: defaultWidth,
            presentationMode: .full,
            canCollapseToRail: false
        )
        let naturalPlacement = ClamshellGuideWindowLayout.placement(
            panelSize: initialFullSize,
            railHeight: ClamshellGuideWindowLayout.defaultCompactRailHeight,
            visibleFrame: visibleFrame,
            settingsWindowFrame: settingsFrame,
            preferExpandedWhenCompact: false
        )
        let effectiveExpanded = naturalPlacement.mode == .compactRail && placementTracker.isRailExpanded

        var targetPlacement: ClamshellGuidePlacement
        var finalSize: ClamshellGuideSize
        let finalMode: ClamshellGuidePresentationMode
        let finalCanCollapseToRail: Bool

        if naturalPlacement.mode == .compactRail && !effectiveExpanded {
            let railWidth = CGFloat(min(ClamshellGuideWindowLayout.compactRailWidth, max(1, visibleFrame.width)))
            let railSize = measuredPanelSize(
                width: railWidth,
                presentationMode: .compactRail,
                canCollapseToRail: false
            )
            targetPlacement = ClamshellGuideWindowLayout.placement(
                panelSize: initialFullSize,
                railHeight: railSize.height,
                visibleFrame: visibleFrame,
                settingsWindowFrame: settingsFrame,
                preferExpandedWhenCompact: false
            )
            finalSize = railSize
            finalMode = .compactRail
            finalCanCollapseToRail = false
        } else if effectiveExpanded {
            finalMode = .full
            finalCanCollapseToRail = true
            finalSize = initialFullSize
            targetPlacement = ClamshellGuideWindowLayout.placement(
                panelSize: initialFullSize,
                railHeight: ClamshellGuideWindowLayout.defaultCompactRailHeight,
                visibleFrame: visibleFrame,
                settingsWindowFrame: settingsFrame,
                preferExpandedWhenCompact: true
            )
            if abs(targetPlacement.frame.width - Double(defaultWidth)) > 0.5 {
                finalSize = measuredPanelSize(
                    width: CGFloat(targetPlacement.frame.width),
                    presentationMode: .full,
                    canCollapseToRail: true
                )
                targetPlacement = ClamshellGuideWindowLayout.placement(
                    panelSize: finalSize,
                    railHeight: ClamshellGuideWindowLayout.defaultCompactRailHeight,
                    visibleFrame: visibleFrame,
                    settingsWindowFrame: settingsFrame,
                    preferExpandedWhenCompact: true
                )
            }
        } else {
            finalMode = .full
            finalCanCollapseToRail = false
            finalSize = initialFullSize
            targetPlacement = naturalPlacement
            if abs(targetPlacement.frame.width - Double(defaultWidth)) > 0.5 {
                finalSize = measuredPanelSize(
                    width: CGFloat(targetPlacement.frame.width),
                    presentationMode: .full,
                    canCollapseToRail: false
                )
                targetPlacement = ClamshellGuideWindowLayout.placement(
                    panelSize: finalSize,
                    railHeight: ClamshellGuideWindowLayout.defaultCompactRailHeight,
                    visibleFrame: visibleFrame,
                    settingsWindowFrame: settingsFrame,
                    preferExpandedWhenCompact: false
                )
            }
        }

        let target = targetPlacement.frame
        let constrainedHeight: CGFloat? = ClamshellGuideWindowLayout.shouldScrollBody(
            naturalHeight: finalSize.height,
            frameHeight: target.height
        ) ? CGFloat(target.height) : nil
        applyRootViewIfNeeded(
            width: CGFloat(target.width),
            maxPanelHeight: constrainedHeight,
            presentationMode: finalMode,
            canCollapseToRail: finalCanCollapseToRail
        )
        let nsRect = NSRect(x: target.x, y: target.y, width: target.width, height: target.height)
        isProgrammaticMove = true
        panel.setFrame(nsRect, display: true)
        isProgrammaticMove = false
        placementTracker.recordAppliedPlacement(
            settingsWindowFrame: settingsFrame,
            visibleScreenFrame: visibleFrame,
            naturalMode: naturalPlacement.mode
        )
    }

    private static func defaultSettingsWindowFrame() -> ClamshellGuideRect? {
        guard let settingsPID = NSRunningApplication.runningApplications(
            withBundleIdentifier: systemSettingsBundleIdentifier
        ).first?.processIdentifier else {
            return nil
        }
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        let primaryScreenHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        guard primaryScreenHeight > 0 else { return nil }

        var bestBounds: CGRect?
        for window in windowList {
            guard let ownerPID = window[kCGWindowOwnerPID as String] as? Int32,
                  ownerPID == settingsPID,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDict = window[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 300,
                  bounds.height >= 200 else {
                continue
            }
            if let current = bestBounds {
                if bounds.width * bounds.height > current.width * current.height {
                    bestBounds = bounds
                }
            } else {
                bestBounds = bounds
            }
        }
        guard let quartzBounds = bestBounds else { return nil }
        let cocoaY = primaryScreenHeight - quartzBounds.origin.y - quartzBounds.height
        return ClamshellGuideRect(
            x: Double(quartzBounds.origin.x),
            y: Double(cocoaY),
            width: Double(quartzBounds.width),
            height: Double(quartzBounds.height)
        )
    }

    private static func defaultVisibleScreenFrame(for settingsFrame: ClamshellGuideRect?) -> ClamshellGuideRect {
        let targetScreen: NSScreen?
        if let settingsFrame {
            let center = NSPoint(
                x: settingsFrame.x + settingsFrame.width / 2,
                y: settingsFrame.y + settingsFrame.height / 2
            )
            targetScreen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens.first
        } else {
            targetScreen = NSScreen.main ?? NSScreen.screens.first
        }
        let rect = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return ClamshellGuideRect(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.width),
            height: Double(rect.height)
        )
    }
}

enum ClamshellGuideCoordinateSpace {
    static let name = "deckbar.clamshellGuide"
}

enum ClamshellGuideLayoutFrameRegion: Hashable, Sendable {
    case expandButton
    case collapseButton
    case openSettingsButton
    case retryButton
    case dismissButton
}

struct ClamshellGuideLayoutFramesKey: PreferenceKey {
    static let defaultValue: [ClamshellGuideLayoutFrameRegion: CGRect] = [:]

    static func reduce(
        value: inout [ClamshellGuideLayoutFrameRegion: CGRect],
        nextValue: () -> [ClamshellGuideLayoutFrameRegion: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct ReportGuideLayoutFramesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var reportGuideLayoutFrames: Bool {
        get { self[ReportGuideLayoutFramesKey.self] }
        set { self[ReportGuideLayoutFramesKey.self] = newValue }
    }
}

private struct GuideFrameReporterModifier: ViewModifier {
    let region: ClamshellGuideLayoutFrameRegion
    @Environment(\.reportGuideLayoutFrames) private var enabled

    func body(content: Content) -> some View {
        if enabled {
            content.background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ClamshellGuideLayoutFramesKey.self,
                        value: [region: geometry.frame(in: .named(ClamshellGuideCoordinateSpace.name))]
                    )
                }
            }
        } else {
            content
        }
    }
}

extension View {
    fileprivate func reportGuideFrame(_ region: ClamshellGuideLayoutFrameRegion) -> some View {
        modifier(GuideFrameReporterModifier(region: region))
    }
}

struct ClamshellAuthGuideView: View {
    static let panelWidth: CGFloat = 328
    private static let surfaceColor = Color(red: 0.10, green: 0.11, blue: 0.15)

    let state: ClamshellAuthGuideState
    var panelWidth: CGFloat = ClamshellAuthGuideView.panelWidth
    var maxPanelHeight: CGFloat? = nil
    var presentationMode: ClamshellGuidePresentationMode = .full
    var canCollapseToRail: Bool = false
    let onOpenSettings: () -> Void
    let onRetry: () -> Void
    let onDismiss: () -> Void
    var onToggleRailExpanded: (() -> Void)? = nil

    private var isCompactWidth: Bool { panelWidth < 300 }
    private var isNarrowWidth: Bool { panelWidth < 250 }
    private var actionBarLayout: ClamshellGuideActionBarLayout {
        ClamshellGuideWindowLayout.actionBarLayout(forWidth: Double(panelWidth))
    }
    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    private let railShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    private var isRecovering: Bool {
        if case .recovering = state.runtimeHealth {
            return true
        }
        return false
    }

    private var borderColor: Color {
        if state.isReady {
            return DeckBarTheme.green.opacity(0.55)
        }
        if state.isApprovedAwaitingRuntime || state.locationBlockerMessage != nil || state.diagnosticMessage != nil {
            return DeckBarTheme.amber.opacity(0.45)
        }
        return Color.white.opacity(0.18)
    }

    private var headerIcon: String {
        if state.isReady { return DeckBarSymbols.checkmarkCircle }
        if state.isApprovedAwaitingRuntime { return DeckBarSymbols.warningFill }
        return DeckBarSymbols.laptop
    }

    private var headerTint: Color {
        if state.isReady { return DeckBarTheme.green }
        if state.isApprovedAwaitingRuntime { return DeckBarTheme.amber }
        return DeckBarTheme.violet
    }

    private var headerTitle: String {
        if state.isReady { return "合盖助手已授权就绪" }
        if state.isApprovedAwaitingRuntime {
            return isRecovering ? "合盖助手正在恢复中" : "合盖助手等待响应"
        }
        return "合盖运行助手授权指引"
    }

    private var headerSubtitle: String {
        if state.isApprovedAwaitingRuntime {
            return isRecovering ? "等待恢复完成" : "等待助手响应"
        }
        return "自动检测中"
    }

    var body: some View {
        Group {
            if presentationMode == .compactRail {
                compactRailBody
            } else {
                fullBody
            }
        }
        .coordinateSpace(name: ClamshellGuideCoordinateSpace.name)
    }

    private var fullBody: some View {
        VStack(alignment: .leading, spacing: isNarrowWidth ? 9 : 12) {
            header

            if maxPanelHeight != nil {
                ScrollView(.vertical, showsIndicators: true) {
                    bodyContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                bodyContent
            }

            actionBar
        }
        .padding(isNarrowWidth ? 10 : (isCompactWidth ? 12 : 16))
        .frame(width: panelWidth, height: maxPanelHeight, alignment: .topLeading)
        .background(Self.surfaceColor, in: shape)
        .overlay(
            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.06), Color.clear],
                    startPoint: .top,
                    endPoint: .center
                )
            )
            .allowsHitTesting(false)
        )
        .overlay(shape.strokeBorder(borderColor, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.48), radius: 22, x: 0, y: 10)
    }

    private var compactRailBody: some View {
        Group {
            if maxPanelHeight != nil {
                ScrollView(.vertical, showsIndicators: false) {
                    compactRailContent
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                compactRailContent
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 9)
        .frame(width: panelWidth, height: maxPanelHeight, alignment: .top)
        .background(Self.surfaceColor, in: railShape)
        .overlay(
            railShape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.06), Color.clear],
                    startPoint: .top,
                    endPoint: .center
                )
            )
            .allowsHitTesting(false)
        )
        .overlay(railShape.strokeBorder(borderColor, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.48), radius: 18, x: 0, y: 8)
    }

    private var compactRailContent: some View {
        VStack(spacing: 7) {
            Image(systemName: headerIcon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(headerTint)
                .frame(width: 28, height: 28)
                .background(
                    headerTint.opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            Button {
                onToggleRailExpanded?()
            } label: {
                Image(systemName: DeckBarSymbols.forward)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .frame(width: 34, height: 26)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开授权指引")
            .help("展开授权指引")
            .reportGuideFrame(.expandButton)

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 24, height: 1)

            if state.isReady {
                railIconButton(
                    systemImage: DeckBarSymbols.close,
                    tint: DeckBarTheme.green.opacity(0.85),
                    foreground: Color.white,
                    label: "立即关闭",
                    region: .dismissButton,
                    action: onDismiss
                )
            } else if state.isApprovedAwaitingRuntime {
                railRetryButton(primary: true)
                railIconButton(
                    systemImage: DeckBarSymbols.close,
                    tint: Color.white.opacity(0.08),
                    foreground: Color.white.opacity(0.84),
                    label: "关闭授权指引",
                    region: .dismissButton,
                    action: onDismiss
                )
            } else {
                railIconButton(
                    systemImage: DeckBarSymbols.settings,
                    tint: DeckBarTheme.accent,
                    foreground: Color.white,
                    label: "再次打开系统设置",
                    region: .openSettingsButton,
                    action: onOpenSettings
                )
                railRetryButton(primary: false)
                railIconButton(
                    systemImage: DeckBarSymbols.close,
                    tint: Color.white.opacity(0.08),
                    foreground: Color.white.opacity(0.84),
                    label: "关闭授权指引",
                    region: .dismissButton,
                    action: onDismiss
                )
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func railIconButton(
        systemImage: String,
        tint: Color,
        foreground: Color,
        label: String,
        region: ClamshellGuideLayoutFrameRegion,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 34, height: 26)
                .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .reportGuideFrame(region)
    }

    private func railRetryButton(primary: Bool) -> some View {
        Button(action: onRetry) {
            Group {
                if state.isChecking {
                    ProgressView()
                        .controlSize(.mini)
                        .colorScheme(.dark)
                } else {
                    Image(systemName: DeckBarSymbols.refresh)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .foregroundStyle(primary ? Color.white : Color.white.opacity(0.92))
            .frame(width: 34, height: 26)
            .background(
                primary ? DeckBarTheme.accent : Color.white.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(state.isChecking)
        .accessibilityLabel("立即重试检测")
        .help("立即重试检测")
        .reportGuideFrame(.retryButton)
    }

    @ViewBuilder
    private var bodyContent: some View {
        VStack(alignment: .leading, spacing: isNarrowWidth ? 9 : 12) {
            if !state.isReady, let blocker = state.locationBlockerMessage {
                calloutBanner(
                    text: blocker,
                    tint: DeckBarTheme.amber,
                    systemImage: DeckBarSymbols.warningFill
                )
            }

            if ClamshellGuideDiagnostics.showsSeparateDiagnosticBanner(
                isReady: state.isReady,
                isApprovedAwaitingRuntime: state.isApprovedAwaitingRuntime,
                diagnosticMessage: state.diagnosticMessage
            ), let diagnostic = state.diagnosticMessage {
                calloutBanner(
                    text: diagnostic,
                    tint: DeckBarTheme.amber,
                    systemImage: DeckBarSymbols.info
                )
            }

            if state.isReady {
                readyCard
            } else if state.isApprovedAwaitingRuntime {
                approvedRuntimeCard
            } else {
                stepsSection
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: isNarrowWidth ? 7 : 9) {
            Image(systemName: headerIcon)
                .font(.system(size: isNarrowWidth ? 12 : 14, weight: .semibold))
                .foregroundStyle(headerTint)
                .frame(width: isNarrowWidth ? 24 : 28, height: isNarrowWidth ? 24 : 28)
                .background(
                    headerTint.opacity(0.18),
                    in: RoundedRectangle(cornerRadius: isNarrowWidth ? 7 : 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(.system(size: isNarrowWidth ? 12 : 13.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.96))
                    .lineLimit(1)
                    .minimumScaleFactor(isNarrowWidth ? 0.85 : 1.0)

                HStack(spacing: 5) {
                    if state.isReady {
                        Circle()
                            .fill(DeckBarTheme.green)
                            .frame(width: 6, height: 6)
                        Text("已就绪")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(DeckBarTheme.green)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .colorScheme(.dark)
                        Text(headerSubtitle)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.68))
                    }
                }
            }

            Spacer(minLength: 4)

            if canCollapseToRail {
                Button {
                    onToggleRailExpanded?()
                } label: {
                    Image(systemName: DeckBarSymbols.back)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起为窄条")
                .help("收起为窄条")
                .reportGuideFrame(.collapseButton)
            }

            Button(action: onDismiss) {
                Image(systemName: DeckBarSymbols.close)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.84))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭授权指引")
            .help("关闭")
        }
    }

    private func calloutBanner(text: String, tint: Color, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(tint.opacity(0.42), lineWidth: 0.9)
        )
    }

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: isNarrowWidth ? 8 : 10) {
            stepRow(
                number: 1,
                title: "向下滚动找到「允许在后台」",
                detail: "注意区分上方的「登录时打开（开机自启）」，需要往下滑到「允许在后台」区域。"
            )
            stepRow(
                number: 2,
                title: "开启 DeckBar 后台开关",
                detail: "打开 DeckBar 右侧开关；若之前已开启但未生效，请先关闭再重新开启一次。"
            )
            stepRow(
                number: 3,
                title: "批准系统授权确认框",
                detail: "如弹出管理员密码或触控 ID 确认框，点击允许即可。就绪后将自动收起本指引。"
            )
        }
        .padding(isNarrowWidth ? 9 : 12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.8)
        )
    }

    private func stepRow(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: isNarrowWidth ? 7 : 9) {
            Text("\(number)")
                .font(.system(size: isNarrowWidth ? 10 : 11, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.white)
                .frame(width: isNarrowWidth ? 18 : 20, height: isNarrowWidth ? 18 : 20)
                .background(DeckBarTheme.accent.opacity(0.85), in: Circle())
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: isNarrowWidth ? 11.5 : 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: isNarrowWidth ? 10.5 : 11, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.76))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var approvedRuntimeCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: DeckBarSymbols.warningFill)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DeckBarTheme.amber)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("系统已批准，无需重复授权")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.96))
                Text(ClamshellGuideDiagnostics.approvedRuntimeDetailMessage(
                    runtimeHealth: state.runtimeHealth,
                    diagnosticMessage: state.diagnosticMessage
                ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(DeckBarTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DeckBarTheme.amber.opacity(0.45), lineWidth: 0.9)
        )
    }

    private var readyCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: DeckBarSymbols.checkmarkCircle)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DeckBarTheme.green)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("合盖助手已授权就绪")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.96))
                Text("权限已生效，现在可直接开启不插电合盖运行。指引窗将自动关闭…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(DeckBarTheme.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DeckBarTheme.green.opacity(0.45), lineWidth: 0.9)
        )
    }

    private var actionBar: some View {
        Group {
            if state.isReady {
                HStack(spacing: 6) {
                    if actionBarLayout != .stacked {
                        Spacer()
                    }
                    Button(action: onDismiss) {
                        Text("立即关闭")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .frame(maxWidth: actionBarLayout == .stacked ? .infinity : nil)
                            .background(DeckBarTheme.green.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .reportGuideFrame(.dismissButton)
                }
            } else if state.isApprovedAwaitingRuntime {
                if actionBarLayout == .stacked {
                    VStack(spacing: 5) {
                        retryButton(fullWidth: true, primary: true)
                        dismissButton(fullWidth: true)
                    }
                } else {
                    HStack(spacing: 6) {
                        retryButton(fullWidth: true, primary: true)
                        dismissButton(fullWidth: false)
                    }
                }
            } else {
                switch actionBarLayout {
                case .inline:
                    HStack(spacing: 6) {
                        openSettingsButton(fullWidth: false)
                        retryButton(fullWidth: false, primary: false)
                        Spacer(minLength: 0)
                        dismissButton(fullWidth: false)
                    }
                case .twoRow:
                    VStack(spacing: 6) {
                        openSettingsButton(fullWidth: true)
                        HStack(spacing: 6) {
                            retryButton(fullWidth: true, primary: false)
                            dismissButton(fullWidth: false)
                        }
                    }
                case .stacked:
                    VStack(spacing: 5) {
                        openSettingsButton(fullWidth: true)
                        retryButton(fullWidth: true, primary: false)
                        dismissButton(fullWidth: true)
                    }
                }
            }
        }
    }

    private func openSettingsButton(fullWidth: Bool) -> some View {
        Button(action: onOpenSettings) {
            Text("再次打开系统设置")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(DeckBarTheme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .reportGuideFrame(.openSettingsButton)
    }

    private func retryButton(fullWidth: Bool, primary: Bool) -> some View {
        Button(action: onRetry) {
            HStack(spacing: 4) {
                if state.isChecking {
                    ProgressView()
                        .controlSize(.mini)
                        .colorScheme(.dark)
                }
                Text("立即重试检测")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(primary ? Color.white : Color.white.opacity(0.92))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(primary ? DeckBarTheme.accent : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(state.isChecking)
        .reportGuideFrame(.retryButton)
    }

    private func dismissButton(fullWidth: Bool = false) -> some View {
        Button(action: onDismiss) {
            Text("关闭")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.74))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .reportGuideFrame(.dismissButton)
    }
}
#endif
