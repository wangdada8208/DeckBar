import DeckBarCore
import Foundation

/// Exposes `DeckBarMacOS`'s SwiftPM resource bundle for lookups and parity tests.
public enum DeckBarMacOSResources {
    public static var bundle: Bundle { .module }
}

/// Typed localization helper for `DeckBarMacOS`.
public enum L10n {
    public static func tr(_ key: String) -> String {
        DeckBarLocalization.string(key, in: DeckBarMacOSResources.bundle)
    }

    public static func tr(_ key: String, _ args: CVarArg...) -> String {
        DeckBarLocalization.formatArray(key, in: DeckBarMacOSResources.bundle, arguments: args)
    }

    // MARK: - Tabs & Common
    public static var tabDisplay: String { tr("tab.display") }
    public static var tabPeripherals: String { tr("tab.peripherals") }
    public static var tabClipboard: String { tr("tab.clipboard") }
    public static var tabSystem: String { tr("tab.system") }
    public static var tabQuota: String { tr("tab.quota") }
    public static var commonBack: String { tr("common.back") }
    public static var commonSettings: String { tr("common.settings") }
    public static var commonOpen: String { tr("common.open") }
    public static var commonRetry: String { tr("common.retry") }
    public static var commonCloseNotice: String { tr("common.close_notice") }
    public static var commonOff: String { tr("common.off") }
    public static var commonIndefinite: String { tr("common.indefinite") }
    public static func commonMinutes(_ minutes: Int) -> String { tr("common.minutes_format", Int64(minutes)) }
    public static func commonHours(_ hours: Int) -> String { tr("common.hours_format", Int64(hours)) }
    public static func commonHoursMinutes(_ hours: Int, _ minutes: Int) -> String { tr("common.hours_minutes_format", Int64(hours), Int64(minutes)) }

    // MARK: - Popover Header & Battery Bar
    public static var popoverHelpOnboarding: String { tr("popover.help.onboarding") }
    public static var popoverHelpSettings: String { tr("popover.help.settings") }
    public static var popoverHelpQuit: String { tr("popover.help.quit") }
    public static func popoverBatteryAdapter(_ spec: String) -> String { tr("popover.battery.adapter", spec) }
    public static func popoverBatteryInput(_ power: String) -> String { tr("popover.battery.input", power) }
    public static func popoverBatteryChargingFlow(_ power: String) -> String { tr("popover.battery.charging_flow", power) }
    public static func popoverBatteryDischargingFlow(_ power: String) -> String { tr("popover.battery.discharging_flow", power) }
    public static func popoverBatteryHealth(_ percent: String) -> String { tr("popover.battery.health", percent) }

    // MARK: - Popover Update Banner
    public static func popoverUpdateDownloading(_ percent: Int) -> String { tr("popover.update.downloading", Int64(percent)) }
    public static var popoverUpdateVerifying: String { tr("popover.update.verifying") }
    public static var popoverUpdateInstalling: String { tr("popover.update.installing") }
    public static func popoverUpdateAvailableTitle(_ version: String) -> String { tr("popover.update.available_title", version) }
    public static var popoverUpdateAvailableDetail: String { tr("popover.update.available_detail") }
    public static var popoverUpdateButton: String { tr("popover.update.button") }
    public static var popoverUpdateDismissHelp: String { tr("popover.update.dismiss_help") }

    // MARK: - Popover Quick Actions
    public static var quickSleepTitle: String { tr("quick.sleep.title") }
    public static var quickSleepSubtitle: String { tr("quick.sleep.subtitle") }
    public static var quickSleepHelp: String { tr("quick.sleep.help") }
    public static var quickKeepAwakeTitle: String { tr("quick.keep_awake.title") }
    public static func quickKeepAwakeHelp(_ description: String) -> String { tr("quick.keep_awake.help", description) }
    public static var quickClamshellTitle: String { tr("quick.clamshell.title") }
    public static var quickClamshellHelpDefault: String { tr("quick.clamshell.help_default") }
    public static var quickStatusOff: String { tr("quick.status.off") }
    public static var quickStatusActive: String { tr("quick.status.active") }
    public static var quickStatusArming: String { tr("quick.status.arming") }
    public static var quickStatusNeedsApproval: String { tr("quick.status.needs_approval") }
    public static var quickStatusTapToView: String { tr("quick.status.tap_to_view") }
    public static var quickPresetOff: String { tr("quick.preset.off") }
    public static var quickPreset15m: String { tr("quick.preset.15m") }
    public static var quickPreset1h: String { tr("quick.preset.1h") }
    public static var quickPreset4h: String { tr("quick.preset.4h") }
    public static var quickPresetIndefinite: String { tr("quick.preset.indefinite") }
    public static var quickClamshellGuide: String { tr("quick.clamshell.guide") }
    public static var quickClamshellRetryCheck: String { tr("quick.clamshell.retry_check") }
    public static var quickClamshellInstallHelper: String { tr("quick.clamshell.install_helper") }
    public static var quickClamshellLoginItems: String { tr("quick.clamshell.login_items") }
    public static var quickClamshellStatusAwaitingApproval: String { tr("quick.clamshell.status.awaiting_approval") }
    public static var quickClamshellStatusNotInstalled: String { tr("quick.clamshell.status.not_installed") }
    public static func quickClamshellStatusUnavailable(_ message: String) -> String { tr("quick.clamshell.status.unavailable", message) }
    public static var quickClamshellStatusNotEnabled: String { tr("quick.clamshell.status.not_enabled") }

    // MARK: - Accessibility
    public static var accessibilitySliderVolume: String { tr("accessibility.slider.volume") }
    public static var accessibilitySliderBrightness: String { tr("accessibility.slider.brightness") }

    // MARK: - Menu Bar Metrics & Status
    public static var metricNetwork: String { tr("metric.network") }
    public static var metricMemory: String { tr("metric.memory") }
    public static var metricTemperature: String { tr("metric.temperature") }
    public static var metricQuota: String { tr("metric.quota") }
    public static func menubarAccessibilityNetwork(_ upload: String, _ download: String) -> String { tr("menubar.accessibility.network", upload, download) }
    public static func menubarAccessibilityMemory(_ percent: String) -> String { tr("menubar.accessibility.memory", percent) }
    public static func menubarAccessibilityTemperature(_ temp: String) -> String { tr("menubar.accessibility.temperature", temp) }
    public static func menubarAccessibilityQuota(_ percent: String) -> String { tr("menubar.accessibility.quota", percent) }
    public static func keepAwakeBatteryAbove(_ percent: Int) -> String { tr("keep_awake.battery_above", Int64(percent)) }

    // MARK: - Display Tab
    public static var displayEmptyTitle: String { tr("display.empty.title") }
    public static var displayEmptyMessage: String { tr("display.empty.message") }
    public static var displayEmptyButton: String { tr("display.empty.button") }
    public static var displayActionSyncBrightness: String { tr("display.action.sync_brightness") }
    public static var displayActionRescan: String { tr("display.action.rescan") }
    public static var displayStatusOnline: String { tr("display.status.online") }
    public static var displayStatusOffline: String { tr("display.status.offline") }
    public static var displaySliderBlackout: String { tr("display.slider.blackout") }
    public static var displayAudioUnmute: String { tr("display.audio.unmute") }
    public static var displayAudioMute: String { tr("display.audio.mute") }
    public static var displayModeNative: String { tr("display.mode.native") }
    public static var displayModeDDC: String { tr("display.mode.ddc") }
    public static var displayModeSoftware: String { tr("display.mode.software") }
    public static var displayBlackoutTitle: String { tr("display.blackout.title") }
    public static var displayBlackoutDetail: String { tr("display.blackout.detail") }

    // MARK: - Peripherals Tab
    public static var peripheralsTitle: String { tr("peripherals.title") }
    public static func peripheralsSummary(_ volumeSummary: String, _ bluetoothCount: Int, _ portCount: Int) -> String {
        tr("peripherals.summary", volumeSummary, Int64(bluetoothCount), Int64(portCount))
    }
    public static var peripheralsRefreshHelp: String { tr("peripherals.refresh_help") }
    public static var peripheralsEjectAll: String { tr("peripherals.eject_all") }
    public static var peripheralsEjectAllHelp: String { tr("peripherals.eject_all_help") }
    public static var peripheralsVolumesEmptyTitle: String { tr("peripherals.volumes.empty_title") }
    public static var peripheralsVolumesEmptyDetail: String { tr("peripherals.volumes.empty_detail") }
    public static var peripheralsBluetoothTitle: String { tr("peripherals.bluetooth.title") }
    public static func peripheralsBluetoothLowBatteryPill(_ count: Int) -> String { tr("peripherals.bluetooth.low_battery_pill", Int64(count)) }
    public static var peripheralsBluetoothRefreshing: String { tr("peripherals.bluetooth.refreshing") }
    public static func peripheralsBluetoothRefreshedAt(_ time: String) -> String { tr("peripherals.bluetooth.refreshed_at", time) }
    public static var peripheralsBluetoothEmptyRefreshing: String { tr("peripherals.bluetooth.empty_refreshing") }
    public static var peripheralsBluetoothEmptyTitle: String { tr("peripherals.bluetooth.empty_title") }
    public static var peripheralsBluetoothEmptyDetail: String { tr("peripherals.bluetooth.empty_detail") }
    public static var peripheralsBluetoothLowBattery: String { tr("peripherals.bluetooth.low_battery") }
    public static var peripheralsBluetoothCharging: String { tr("peripherals.bluetooth.charging") }
    public static var peripheralsBluetoothConnected: String { tr("peripherals.bluetooth.connected") }
    public static var peripheralsMouseTitle: String { tr("peripherals.mouse.title") }
    public static var peripheralsMouseTrackpadSafePill: String { tr("peripherals.mouse.trackpad_safe_pill") }
    public static var peripheralsMouseReverseTitle: String { tr("peripherals.mouse.reverse_title") }
    public static var peripheralsMouseReverseDetail: String { tr("peripherals.mouse.reverse_detail") }
    public static var peripheralsMouseSmoothTitle: String { tr("peripherals.mouse.smooth_title") }
    public static var peripheralsMouseSmoothDetail: String { tr("peripherals.mouse.smooth_detail") }
    public static var peripheralsMouseSmoothness: String { tr("peripherals.mouse.smoothness") }
    public static func peripheralsMouseStrengthLight(_ value: String) -> String { tr("peripherals.mouse.strength.light", value) }
    public static func peripheralsMouseStrengthSoft(_ value: String) -> String { tr("peripherals.mouse.strength.soft", value) }
    public static func peripheralsMouseStrengthStandard(_ value: String) -> String { tr("peripherals.mouse.strength.standard", value) }
    public static var peripheralsMouseAccessibilityNotice: String { tr("peripherals.mouse.accessibility_notice") }
    public static var peripheralsMouseOpenAccessibility: String { tr("peripherals.mouse.open_accessibility") }
    public static var peripheralsMouseRecheckAccessibility: String { tr("peripherals.mouse.recheck_accessibility") }
    public static var peripheralsUsbCTitle: String { tr("peripherals.usbc.title") }
    public static var peripheralsVolumeUsb2Pill: String { tr("peripherals.volume.usb2_pill") }
    public static var peripheralsVolumeEjecting: String { tr("peripherals.volume.ejecting") }
    public static var peripheralsVolumeEject: String { tr("peripherals.volume.eject") }
    public static func peripheralsVolumeEjectHelp(_ name: String) -> String { tr("peripherals.volume.eject_help", name) }
    public static func peripheralsVolumeCapacity(_ available: String, _ total: String) -> String { tr("peripherals.volume.capacity", available, total) }
    public static func peripheralsVolumeFreePercent(_ percent: Int) -> String { tr("peripherals.volume.free_percent", Int64(percent)) }
    public static var peripheralsVolumeUsb2Warning: String { tr("peripherals.volume.usb2_warning") }
    public static func peripheralsVolumeEjectedOne(_ name: String) -> String { tr("peripherals.volume.ejected_one", name) }
    public static func peripheralsVolumeEjectedAll(_ count: Int) -> String { tr("peripherals.volume.ejected_all", Int64(count)) }

    // MARK: - AirPods High Stereo Card
    public static var airpodsCardTitle: String { tr("airpods.card.title") }
    public static var airpodsCardToggle: String { tr("airpods.card.toggle") }
    public static var airpodsCardToggleHelp: String { tr("airpods.card.toggle_help") }
    public static var airpodsCardMicInput: String { tr("airpods.card.mic_input") }
    public static var airpodsCardRoutingFollowSystem: String { tr("airpods.card.routing.follow_system") }
    public static var airpodsCardRoutingBuiltIn: String { tr("airpods.card.routing.built_in") }
    public static var airpodsCardRoutingHeadset: String { tr("airpods.card.routing.headset") }
    public static var airpodsCardProPrompt: String { tr("airpods.card.pro_prompt") }
    public static var airpodsCardActivate: String { tr("airpods.card.activate") }
    public static func airpodsCardCurrentInput(_ name: String) -> String { tr("airpods.card.current_input", name) }
    public static var airpodsCardNoMic: String { tr("airpods.card.no_mic") }
    public static var airpodsCardRouteFailed: String { tr("airpods.card.route_failed") }
    public static var airpodsCardHeadsetPicker: String { tr("airpods.card.headset_picker") }
    public static var airpodsCardSampleRateUnknown: String { tr("airpods.card.sample_rate_unknown") }
    public static var airpodsCardMicPermissionNeeded: String { tr("airpods.card.mic_permission_needed") }
    public static var airpodsCardOpenMicSettings: String { tr("airpods.card.open_mic_settings") }
    public static var airpodsCardMicPermissionPrompt: String { tr("airpods.card.mic_permission_prompt") }
    public static var airpodsCardMicNotReady: String { tr("airpods.card.mic_not_ready") }
    public static var airpodsCardMoreOptions: String { tr("airpods.card.more_options") }
    public static var airpodsCardInstantMic: String { tr("airpods.card.instant_mic") }
    public static var airpodsCardIdlePause: String { tr("airpods.card.idle_pause") }
    public static var airpodsCardKeepActivePlaying: String { tr("airpods.card.keep_active_playing") }
    public static var airpodsCardAutoEnableConnect: String { tr("airpods.card.auto_enable_connect") }
    public static var airpodsCardPauseOnSleep: String { tr("airpods.card.pause_on_sleep") }
    public static var airpodsCardPauseOnLock: String { tr("airpods.card.pause_on_lock") }
    public static var airpodsCardFooterNote: String { tr("airpods.card.footer_note") }
    public static var airpodsCardHintFollowSystem: String { tr("airpods.card.hint.follow_system") }
    public static var airpodsCardHintBuiltIn: String { tr("airpods.card.hint.built_in") }
    public static var airpodsCardHintHeadset: String { tr("airpods.card.hint.headset") }

    // MARK: - USB-C Ports Tab
    public static var usbcLockDetail: String { tr("usbc.lock_detail") }
    public static var usbcHonestyBanner: String { tr("usbc.honesty_banner") }
    public static func usbcErrorBanner(_ error: String) -> String { tr("usbc.error_banner", error) }
    public static var usbcEmptyTitle: String { tr("usbc.empty.title") }
    public static var usbcEmptyMessage: String { tr("usbc.empty.message") }
    public static var usbcEmptyButton: String { tr("usbc.empty.button") }
    public static var usbcLoadingTitle: String { tr("usbc.loading.title") }
    public static var usbcLoadingDetail: String { tr("usbc.loading.detail") }
    public static var usbcDeviceUnconnected: String { tr("usbc.device.unconnected") }
    public static var usbcMetricSpeed: String { tr("usbc.metric.speed") }
    public static var usbcMetricPower: String { tr("usbc.metric.power") }
    public static var usbcMetricPowerStatus: String { tr("usbc.metric.power_status") }
    public static var usbcMetricPowerActive: String { tr("usbc.metric.power_active") }
    public static var usbcMetricVideo: String { tr("usbc.metric.video") }
    public static var usbcVideoDPActive: String { tr("usbc.video.dp_active") }
    public static var usbcVideoUnconnected: String { tr("usbc.video.unconnected") }
    public static var usbcVideoInactive: String { tr("usbc.video.inactive") }
    public static var usbcSpeedChargingOnly: String { tr("usbc.speed.charging_only") }
    public static var usbcSpeedUnreported: String { tr("usbc.speed.unreported") }
    public static func usbcPortNumbered(_ number: Int) -> String { tr("usbc.port.usb_c_numbered", Int64(number)) }
    public static func usbcPortGeneric(_ id: String) -> String { tr("usbc.port.generic", id) }
    public static var usbcPowerVoltageCurrentReported: String { tr("usbc.power.voltage_current_reported") }
    public static var usbcPowerUnreported: String { tr("usbc.power.unreported") }
    public static func usbcPowerProfile(_ spec: String) -> String { tr("usbc.power.profile_format", spec) }
    public static func usbcPowerRealtimeInput(_ power: String) -> String { tr("usbc.power.realtime_input", power) }

    // MARK: - Clipboard Tab
    public static var clipboardSearchPlaceholder: String { tr("clipboard.search_placeholder") }
    public static var clipboardClearSearch: String { tr("clipboard.clear_search") }
    public static var clipboardPauseRecording: String { tr("clipboard.pause_recording") }
    public static var clipboardResumeRecording: String { tr("clipboard.resume_recording") }
    public static var clipboardClearUnpinned: String { tr("clipboard.clear_unpinned") }
    public static var clipboardPausedBanner: String { tr("clipboard.paused_banner") }
    public static var clipboardResumeButton: String { tr("clipboard.resume_button") }
    public static var clipboardFooterHotkeyEnabled: String { tr("clipboard.footer.hotkey_enabled") }
    public static var clipboardFooterHotkeyDisabled: String { tr("clipboard.footer.hotkey_disabled") }
    public static func clipboardCount(_ count: Int) -> String { tr("clipboard.count", Int64(count)) }
    public static var clipboardEmptyTitle: String { tr("clipboard.empty.title") }
    public static var clipboardEmptyNoMatchTitle: String { tr("clipboard.empty.no_match_title") }
    public static var clipboardEmptyMessage: String { tr("clipboard.empty.message") }
    public static var clipboardEmptyNoMatchMessage: String { tr("clipboard.empty.no_match_message") }
    public static var clipboardItemCopyHelp: String { tr("clipboard.item.copy_help") }
    public static var clipboardItemUnpin: String { tr("clipboard.item.unpin") }
    public static var clipboardItemPin: String { tr("clipboard.item.pin") }
    public static var clipboardItemDelete: String { tr("clipboard.item.delete") }
    public static func clipboardItemImageLabel(_ width: Int, _ height: Int, _ size: String) -> String {
        tr("clipboard.item.image_label", Int64(width), Int64(height), size)
    }
    public static var clipboardItemPinnedBadge: String { tr("clipboard.item.pinned_badge") }
    public static var clipboardFeedbackCopied: String { tr("clipboard.feedback.copied") }

    // MARK: - System Tab & Process Drilldown
    public static var systemSamplingTitle: String { tr("system.sampling.title") }
    public static var systemSamplingMessage: String { tr("system.sampling.message") }
    public static func systemCpuPCores(_ value: String) -> String { tr("system.cpu.p_cores", value) }
    public static func systemCpuECores(_ value: String) -> String { tr("system.cpu.e_cores", value) }
    public static var systemNetworkTitle: String { tr("system.network.title") }
    public static var systemMemoryTitle: String { tr("system.memory.title") }
    public static var systemDiskTitle: String { tr("system.disk.title") }
    public static var systemDiskAvailable: String { tr("system.disk.available") }
    public static func systemDiskRead(_ rate: String) -> String { tr("system.disk.read", rate) }
    public static func systemDiskWrite(_ rate: String) -> String { tr("system.disk.write", rate) }
    public static func systemMemoryBreakdown(_ app: String, _ wired: String, _ compressed: String, _ cached: String) -> String {
        tr("system.memory.breakdown", app, wired, compressed, cached)
    }
    public static var systemDiskFallbackDetail: String { tr("system.disk.fallback_detail") }
    public static func systemDiskPurgeableDetail(_ immediate: String, _ extra: String) -> String {
        tr("system.disk.purgeable_detail", immediate, extra)
    }
    public static var systemPressureNormal: String { tr("system.pressure.normal") }
    public static var systemPressureWarning: String { tr("system.pressure.warning") }
    public static var systemPressureCritical: String { tr("system.pressure.critical") }
    public static var systemPressureUnknown: String { tr("system.pressure.unknown") }
    public static func systemDrilldownHelp(_ title: String) -> String { tr("system.drilldown.help", title) }
    public static var systemMetricTemperature: String { tr("system.metric.temperature") }
    public static var systemMetricFan: String { tr("system.metric.fan") }
    public static var systemMetricPower: String { tr("system.metric.power") }
    public static var systemFanUnavailable: String { tr("system.fan.unavailable") }
    public static var systemPowerAdapter: String { tr("system.power.adapter") }
    public static var systemPowerLiveInput: String { tr("system.power.live_input") }
    public static var systemPowerBatteryCharging: String { tr("system.power.battery_charging") }
    public static var systemPowerBatteryDischarging: String { tr("system.power.battery_discharging") }
    public static var systemPowerSystemLoad: String { tr("system.power.system_load") }
    public static var systemBatteryCharging: String { tr("system.battery.charging") }
    public static var systemBatteryACFull: String { tr("system.battery.ac_full") }
    public static var systemBatteryACPower: String { tr("system.battery.ac_power") }
    public static var systemBatteryOnBattery: String { tr("system.battery.on_battery") }
    public static var processReadableOnlyNote: String { tr("process.readable_only_note") }
    public static var processRefreshHelp: String { tr("process.refresh_help") }
    public static var processActivityMonitorHelp: String { tr("process.activity_monitor_help") }
    public static var processNetworkUnavailableTitle: String { tr("process.network_unavailable_title") }
    public static func processDiskRW(_ read: String, _ write: String) -> String { tr("process.disk_rw", read, write) }
    public static var processConfirmKill: String { tr("process.confirm_kill") }
    public static var processKill: String { tr("process.kill") }
    public static func processFeedbackRequested(_ name: String) -> String { tr("process.feedback.requested", name) }
    public static func processFeedbackProtected(_ name: String) -> String { tr("process.feedback.protected", name) }
    public static func processFeedbackPermissionDenied(_ name: String) -> String { tr("process.feedback.permission_denied", name) }
    public static func processFeedbackAlreadyExited(_ name: String) -> String { tr("process.feedback.already_exited", name) }
    public static func processFeedbackFailed(_ name: String, _ message: String) -> String { tr("process.feedback.failed", name, message) }
    public static var processFeedbackIdentityChanged: String { tr("process.feedback.identity_changed") }
    public static var processNetworkUnavailableDetail: String { tr("process.network.unavailable_detail") }

    // MARK: - Agent Quota Tab
    public static var quotaLockDetail: String { tr("quota.lock_detail") }
    public static var quotaEmptyTitle: String { tr("quota.empty.title") }
    public static var quotaEmptyMessage: String { tr("quota.empty.message") }
    public static var quotaEmptyButton: String { tr("quota.empty.button") }
    public static var quotaHeaderTitle: String { tr("quota.header.title") }
    public static func quotaHeaderDetectedCount(_ count: Int) -> String { tr("quota.header.detected_count", Int64(count)) }
    public static var quotaRefreshAllHelp: String { tr("quota.refresh_all_help") }
    public static var quotaShowUninstalled: String { tr("quota.show_uninstalled") }
    public static var quotaRemainingLabel: String { tr("quota.remaining_label") }
    public static func quotaUpdatedAt(_ time: String) -> String { tr("quota.updated_at", time) }
    public static var quotaBadgeNormal: String { tr("quota.badge.normal") }
    public static var quotaBadgeLow: String { tr("quota.badge.low") }
    public static var quotaBadgeExhausted: String { tr("quota.badge.exhausted") }
    public static var quotaBadgeUnauthenticated: String { tr("quota.badge.unauthenticated") }
    public static var quotaBadgeUnavailable: String { tr("quota.badge.unavailable") }

    // MARK: - Pro Feature Lock Card
    public static var proLockPricing: String { tr("pro.lock.pricing") }
    public static var proLockCTA: String { tr("pro.lock.cta") }

    // MARK: - Protection Indicator Card & Controller
    public static var protectionCardTitle: String { tr("protection.card.title") }
    public static var protectionCardBadge: String { tr("protection.card.badge") }
    public static var protectionCardDetail: String { tr("protection.card.detail") }
    public static var protectionCardToggle: String { tr("protection.card.toggle") }
    public static var protectionCardAuthorize: String { tr("protection.card.authorize") }
    public static var protectionStatusUnsupportedReason: String { tr("protection.status.unsupported_reason") }
    public static var protectionStatusUnsupportedDetail: String { tr("protection.status.unsupported_detail") }
    public static var protectionStatusFirstTimeDetail: String { tr("protection.status.first_time_detail") }
    public static var protectionErrorWrongPrefsDir: String { tr("protection.error.wrong_prefs_dir") }
    public static var protectionErrorWrongUAPlist: String { tr("protection.error.wrong_ua_plist") }
    public static var protectionStatusNeedsBoth: String { tr("protection.status.needs_both") }
    public static var protectionStatusNeedsPrefsDir: String { tr("protection.status.needs_prefs_dir") }
    public static var protectionStatusNeedsUAPlist: String { tr("protection.status.needs_ua_plist") }
    public static var protectionStatusActiveFull: String { tr("protection.status.active_full") }
    public static var protectionStatusActiveIconOnly: String { tr("protection.status.active_icon_only") }
    public static var protectionStatusRestored: String { tr("protection.status.restored") }
    public static var protectionStatusReady: String { tr("protection.status.ready") }
    public static var protectionPanelPrompt: String { tr("protection.panel.prompt") }
    public static var protectionPanelPrefsTitle: String { tr("protection.panel.prefs_title") }
    public static var protectionPanelPrefsMessage: String { tr("protection.panel.prefs_message") }
    public static var protectionPanelUATitle: String { tr("protection.panel.ua_title") }
    public static var protectionPanelUAMessage: String { tr("protection.panel.ua_message") }

    // MARK: - Settings View
    public static var settingsProUnlocked: String { tr("settings.pro.unlocked") }
    public static var settingsProFree: String { tr("settings.pro.free") }
    public static var settingsProDeactivate: String { tr("settings.pro.deactivate") }
    public static var settingsProKeyPlaceholder: String { tr("settings.pro.key_placeholder") }
    public static var settingsProActivate: String { tr("settings.pro.activate") }
    public static var settingsProBuyButton: String { tr("settings.pro.buy_button") }
    public static func settingsProDetailLicensed(_ email: String) -> String { tr("settings.pro.detail_licensed", email) }
    public static var settingsProDetailSourceBuild: String { tr("settings.pro.detail_source_build") }
    public static var settingsProDetailFree: String { tr("settings.pro.detail_free") }
    public static var settingsSectionStartup: String { tr("settings.section.startup") }
    public static var settingsStartupLaunchTitle: String { tr("settings.startup.launch_title") }
    public static var settingsStartupLaunchDetail: String { tr("settings.startup.launch_detail") }
    public static var settingsSectionLanguage: String { tr("settings.section.language") }
    public static var settingsLanguageTitle: String { tr("settings.language.title") }
    public static var settingsLanguageDetail: String { tr("settings.language.detail") }
    public static func settingsLanguageName(_ language: DeckBarLanguage) -> String {
        switch language {
        case .system: return tr("settings.language.system")
        case .english: return tr("settings.language.english")
        case .simplifiedChinese: return tr("settings.language.simplified_chinese")
        }
    }
    public static var settingsSectionMenuBar: String { tr("settings.section.menubar") }
    public static var settingsMenuBarSummaryTitle: String { tr("settings.menubar.summary_title") }
    public static var settingsMenuBarSummaryDetail: String { tr("settings.menubar.summary_detail") }
    public static var settingsMenuBarShowIcon: String { tr("settings.menubar.show_icon") }
    public static var settingsSectionProtection: String { tr("settings.section.protection") }
    public static var settingsSectionClipboard: String { tr("settings.section.clipboard") }
    public static var settingsClipboardEnableTitle: String { tr("settings.clipboard.enable_title") }
    public static var settingsClipboardEnableDetail: String { tr("settings.clipboard.enable_detail") }
    public static var settingsClipboardHotkeyTitle: String { tr("settings.clipboard.hotkey_title") }
    public static var settingsClipboardHotkeyDetail: String { tr("settings.clipboard.hotkey_detail") }
    public static var settingsClipboardPasteTitle: String { tr("settings.clipboard.paste_title") }
    public static var settingsClipboardPasteDetail: String { tr("settings.clipboard.paste_detail") }
    public static var settingsClipboardNoAccessibility: String { tr("settings.clipboard.no_accessibility") }
    public static var settingsClipboardGrantButton: String { tr("settings.clipboard.grant_button") }
    public static var settingsSectionUpdates: String { tr("settings.section.updates") }
    public static var settingsUpdatesCurrentVersion: String { tr("settings.updates.current_version") }
    public static var settingsUpdatesCheckButton: String { tr("settings.updates.check_button") }
    public static func settingsUpdatesNewVersion(_ version: String) -> String { tr("settings.updates.new_version", version) }
    public static var settingsUpdatesNoNotes: String { tr("settings.updates.no_notes") }
    public static var settingsUpdatesAutoCheckTitle: String { tr("settings.updates.auto_check_title") }
    public static var settingsUpdatesAutoCheckDetail: String { tr("settings.updates.auto_check_detail") }
    public static var settingsUpdatesPrivateRepoTitle: String { tr("settings.updates.private_repo_title") }
    public static var settingsUpdatesPrivateRepoDetail: String { tr("settings.updates.private_repo_detail") }
    public static var settingsUpdatesTokenPlaceholder: String { tr("settings.updates.token_placeholder") }
    public static var settingsUpdatesSaveKeychain: String { tr("settings.updates.save_keychain") }
    public static var settingsUpdatesClearToken: String { tr("settings.updates.clear_token") }
    public static var settingsUpdatesTokenOptional: String { tr("settings.updates.token_optional") }
    public static var settingsUpdatesStatusIdle: String { tr("settings.updates.status.idle") }
    public static var settingsUpdatesStatusChecking: String { tr("settings.updates.status.checking") }
    public static func settingsUpdatesStatusUpToDate(_ time: String) -> String { tr("settings.updates.status.up_to_date", time) }
    public static func settingsUpdatesStatusAvailable(_ version: String) -> String { tr("settings.updates.status.available", version) }
    public static func settingsUpdatesStatusDownloading(_ percent: Int) -> String { tr("settings.updates.status.downloading", Int64(percent)) }
    public static var settingsUpdatesStatusVerifying: String { tr("settings.updates.status.verifying") }
    public static var settingsUpdatesStatusInstalling: String { tr("settings.updates.status.installing") }
    public static var settingsUpdatesSourceGhCli: String { tr("settings.updates.source.gh_cli") }
    public static var settingsUpdatesSourceKeychain: String { tr("settings.updates.source.keychain") }
    public static var settingsUpdatesSourceFile: String { tr("settings.updates.source.file") }
    public static var settingsUpdatesSourceEnv: String { tr("settings.updates.source.env") }
    public static var settingsUpdatesSourcePublic: String { tr("settings.updates.source.public") }
    public static var settingsSectionHelp: String { tr("settings.section.help") }
    public static var settingsHelpOnboardingTitle: String { tr("settings.help.onboarding_title") }
    public static var settingsHelpOnboardingDetail: String { tr("settings.help.onboarding_detail") }
    public static var settingsSectionAbout: String { tr("settings.section.about") }
    public static var settingsAboutQuitDetail: String { tr("settings.about.quit_detail") }
    public static var settingsAboutQuitButton: String { tr("settings.about.quit_button") }

    // MARK: - Onboarding View
    public static var onboardingSkip: String { tr("onboarding.skip") }
    public static var onboardingStep1Title: String { tr("onboarding.step1.title") }
    public static var onboardingStep1Detail: String { tr("onboarding.step1.detail") }
    public static var onboardingStep2Title: String { tr("onboarding.step2.title") }
    public static var onboardingStep2Detail: String { tr("onboarding.step2.detail") }
    public static var onboardingStep2LaunchTitle: String { tr("onboarding.step2.launch_title") }
    public static var onboardingStep2LaunchDetail: String { tr("onboarding.step2.launch_detail") }
    public static var onboardingStep2MetricsTitle: String { tr("onboarding.step2.metrics_title") }
    public static var onboardingStep2MetricsDetail: String { tr("onboarding.step2.metrics_detail") }
    public static var onboardingStep3Title: String { tr("onboarding.step3.title") }
    public static var onboardingStep3Detail: String { tr("onboarding.step3.detail") }
    public static var onboardingPrevious: String { tr("onboarding.previous") }
    public static var onboardingNext: String { tr("onboarding.next") }
    public static var onboardingFinish: String { tr("onboarding.finish") }
    public static var onboardingPreviewTitle: String { tr("onboarding.preview.title") }
    public static var onboardingPreviewNone: String { tr("onboarding.preview.none") }
    public static var onboardingPreviewLocation: String { tr("onboarding.preview.location") }
    public static var onboardingTileDisplayTitle: String { tr("onboarding.tile.display.title") }
    public static var onboardingTileDisplayDetail: String { tr("onboarding.tile.display.detail") }
    public static var onboardingTilePeripheralsTitle: String { tr("onboarding.tile.peripherals.title") }
    public static var onboardingTilePeripheralsDetail: String { tr("onboarding.tile.peripherals.detail") }
    public static var onboardingTileClipboardTitle: String { tr("onboarding.tile.clipboard.title") }
    public static var onboardingTileClipboardDetail: String { tr("onboarding.tile.clipboard.detail") }
    public static var onboardingTileSystemTitle: String { tr("onboarding.tile.system.title") }
    public static var onboardingTileSystemDetail: String { tr("onboarding.tile.system.detail") }
    public static var onboardingPermDisplayTitle: String { tr("onboarding.perm.display.title") }
    public static var onboardingPermDisplayDetail: String { tr("onboarding.perm.display.detail") }
    public static var onboardingPermClamshellTitle: String { tr("onboarding.perm.clamshell.title") }
    public static var onboardingPermClamshellDetail: String { tr("onboarding.perm.clamshell.detail") }
    public static var onboardingPermQuotaTitle: String { tr("onboarding.perm.quota.title") }
    public static var onboardingPermQuotaDetail: String { tr("onboarding.perm.quota.detail") }

    // MARK: - Licensing, Helper & Update Installer Backends
    public static var licenseErrorSavedInvalid: String { tr("license.error.saved_invalid") }
    public static var licenseErrorEmptyKey: String { tr("license.error.empty_key") }
    public static var licenseErrorSaveFailed: String { tr("license.error.save_failed") }
    public static func helperErrorLeaseRange(_ minSeconds: Int, _ maxSeconds: Int) -> String {
        tr("helper.error.lease_range", Int64(minSeconds), Int64(maxSeconds))
    }
    public static func helperErrorPmsetFailed(_ status: Int32) -> String { tr("helper.error.pmset_failed", Int64(status)) }
    public static var helperErrorPlistMissing: String { tr("helper.error.plist_missing") }
    public static var helperErrorUnknownStatus: String { tr("helper.error.unknown_status") }
    public static func helperErrorTimeout(_ seconds: Int) -> String { tr("helper.error.timeout", Int64(seconds)) }
    public static var installerErrorQuarantine: String { tr("installer.error.quarantine") }
    public static var installerErrorNoAtomicSwap: String { tr("installer.error.no_atomic_swap") }
    public static var installerErrorCopyFailed: String { tr("installer.error.copy_failed") }
    public static var installerErrorCorruptedPlist: String { tr("installer.error.corrupted_plist") }
    public static var installerErrorLaunchFailed: String { tr("installer.error.launch_failed") }
}
