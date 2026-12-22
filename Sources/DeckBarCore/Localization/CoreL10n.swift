import Foundation

/// Typed localization helper for `DeckBarCore`.
public enum CoreL10n {
    private static func tr(_ key: String) -> String {
        DeckBarLocalization.string(key, in: DeckBarCoreResources.bundle)
    }

    private static func tr(_ key: String, _ args: CVarArg...) -> String {
        DeckBarLocalization.formatArray(key, in: DeckBarCoreResources.bundle, arguments: args)
    }

    // MARK: - Features
    public static var featureBasicTelemetry: String { tr("feature.basic_telemetry") }
    public static var featureSoftwareDimming: String { tr("feature.software_dimming") }
    public static var featureClipboardHistory: String { tr("feature.clipboard_history") }
    public static var featureBluetoothPeripheralList: String { tr("feature.bluetooth_peripheral_list") }
    public static var featureExternalVolumeEject: String { tr("feature.external_volume_eject") }
    public static var featureKeepAwakeDisplay: String { tr("feature.keep_awake_display") }
    public static var featureAutoUpdate: String { tr("feature.auto_update") }
    public static var featureAgentQuota: String { tr("feature.agent_quota") }
    public static var featureBluetoothMicRouting: String { tr("feature.bluetooth_mic_routing") }
    public static var featureUsbCDiagnostics: String { tr("feature.usbc_diagnostics") }
    public static var featureProcessDrilldown: String { tr("feature.process_drilldown") }
    public static var featureDDCHardwareBrightness: String { tr("feature.ddc_hardware_brightness") }
    public static var featureClamshellKeepAwake: String { tr("feature.clamshell_keep_awake") }
    public static var featureSmoothMouseScroll: String { tr("feature.smooth_mouse_scroll") }
    public static var featureClipboardProFeatures: String { tr("feature.clipboard_pro_features") }

    // MARK: - License Errors
    public static var licenseErrorInvalidFormat: String { tr("license.error.invalid_format") }
    public static var licenseErrorInvalidPrefix: String { tr("license.error.invalid_prefix") }
    public static var licenseErrorInvalidEncoding: String { tr("license.error.invalid_encoding") }
    public static var licenseErrorInvalidPayload: String { tr("license.error.invalid_payload") }
    public static func licenseErrorUnsupportedVersion(_ version: Int) -> String { tr("license.error.unsupported_version", Int64(version)) }
    public static func licenseErrorUnsupportedTier(_ tier: String) -> String { tr("license.error.unsupported_tier", tier) }
    public static func licenseErrorMissingField(_ field: String) -> String { tr("license.error.missing_field", field) }
    public static var licenseErrorInvalidSignature: String { tr("license.error.invalid_signature") }
    public static var licenseErrorInvalidPublicKey: String { tr("license.error.invalid_public_key") }

    // MARK: - Process Activity / SystemMetricCategory
    public static var processCategoryCPUShort: String { tr("process.category.cpu.short") }
    public static var processCategoryCPUDetail: String { tr("process.category.cpu.detail") }
    public static var processCategoryCPUSampling: String { tr("process.category.cpu.sampling") }
    public static var processCategoryCPUEmptyTitle: String { tr("process.category.cpu.empty_title") }
    public static var processCategoryCPUEmptyMessage: String { tr("process.category.cpu.empty_message") }

    public static var processCategoryNetworkShort: String { tr("process.category.network.short") }
    public static var processCategoryNetworkDetail: String { tr("process.category.network.detail") }
    public static var processCategoryNetworkSampling: String { tr("process.category.network.sampling") }
    public static var processCategoryNetworkEmptyTitle: String { tr("process.category.network.empty_title") }
    public static var processCategoryNetworkEmptyMessage: String { tr("process.category.network.empty_message") }

    public static var processCategoryMemoryShort: String { tr("process.category.memory.short") }
    public static var processCategoryMemoryDetail: String { tr("process.category.memory.detail") }
    public static var processCategoryMemorySampling: String { tr("process.category.memory.sampling") }
    public static var processCategoryMemoryEmptyTitle: String { tr("process.category.memory.empty_title") }
    public static var processCategoryMemoryEmptyMessage: String { tr("process.category.memory.empty_message") }

    public static var processCategoryDiskShort: String { tr("process.category.disk.short") }
    public static var processCategoryDiskDetail: String { tr("process.category.disk.detail") }
    public static var processCategoryDiskSampling: String { tr("process.category.disk.sampling") }
    public static var processCategoryDiskEmptyTitle: String { tr("process.category.disk.empty_title") }
    public static var processCategoryDiskEmptyMessage: String { tr("process.category.disk.empty_message") }

    public static func processDiskReadWrite(_ read: String, _ write: String) -> String { tr("process.disk.read_write", read, write) }
    public static func processDiskRead(_ read: String) -> String { tr("process.disk.read", read) }
    public static func processDiskWrite(_ write: String) -> String { tr("process.disk.write", write) }

    // MARK: - Agent Quota
    public static var quotaQueryTimeout: String { tr("quota.query_timeout") }
    public static func quotaAlertCriticalTitle(_ provider: String) -> String { tr("quota.alert.critical_title", provider) }
    public static func quotaAlertLowTitle(_ provider: String) -> String { tr("quota.alert.low_title", provider) }
    public static func quotaAlertRemainingBody(_ percent: String) -> String { tr("quota.alert.remaining_body", percent) }

    public static var quotaResetSoon: String { tr("quota.reset.soon") }
    public static func quotaResetDaysHours(_ days: Int, _ hours: Int) -> String { tr("quota.reset.days_hours", Int64(days), Int64(hours)) }
    public static func quotaResetDays(_ days: Int) -> String { tr("quota.reset.days", Int64(days)) }
    public static func quotaResetHoursMinutes(_ hours: Int, _ minutes: Int) -> String { tr("quota.reset.hours_minutes", Int64(hours), Int64(minutes)) }
    public static func quotaResetHours(_ hours: Int) -> String { tr("quota.reset.hours", Int64(hours)) }
    public static func quotaResetMinutes(_ minutes: Int) -> String { tr("quota.reset.minutes", Int64(minutes)) }
    public static func quotaSummaryTightest(_ label: String) -> String { tr("quota.summary.tightest", label) }
    public static func quotaSummaryUsed(_ percent: String) -> String { tr("quota.summary.used", percent) }

    public static func quotaCredentialsNotFound(_ provider: String) -> String { tr("quota.provider.credentials_not_found", provider) }
    public static func quotaCredentialsExpired(_ provider: String) -> String { tr("quota.provider.credentials_expired", provider) }
    public static func quotaNotInstalled(_ provider: String) -> String { tr("quota.provider.not_installed", provider) }
    public static func quotaSessionExpired(_ provider: String) -> String { tr("quota.provider.session_expired", provider) }
    public static func quotaAccessDenied(_ provider: String) -> String { tr("quota.provider.access_denied", provider) }
    public static func quotaEndpointHTTPStatus(_ provider: String, _ statusCode: Int) -> String { tr("quota.provider.http_status", provider, Int64(statusCode)) }
    public static func quotaResponseUnrecognized(_ provider: String) -> String { tr("quota.provider.response_unrecognized", provider) }
    public static func quotaRateLimited(_ provider: String) -> String { tr("quota.provider.rate_limited", provider) }
    public static var quotaTimeoutSuffixDefault: String { tr("quota.provider.timeout_suffix_default") }
    public static func quotaTimeoutWithSuffix(_ provider: String, _ suffix: String) -> String { tr("quota.provider.timeout_with_suffix", provider, suffix) }
    public static func quotaNetworkUnreachable(_ provider: String) -> String { tr("quota.provider.network_unreachable", provider) }
    public static func quotaQueryCancelled(_ provider: String) -> String { tr("quota.provider.query_cancelled", provider) }
    public static func quotaEndpointUnavailable(_ provider: String) -> String { tr("quota.provider.endpoint_unavailable", provider) }

    public static var quotaLocalCache: String { tr("quota.local_cache") }
    public static var quotaLocalCacheCorruptedSuffix: String { tr("quota.local_cache_corrupted_suffix") }
    public static var quotaAntigravityTokenExpired: String { tr("quota.antigravity.token_expired") }
    public static func quotaAntigravityNoNetworkNoCache(_ suffix: String) -> String { tr("quota.antigravity.no_network_no_cache", suffix) }
    public static var quotaWindowFiveHourWindow: String { tr("quota.window.five_hour_window") }
    public static var quotaWindowWeeklyWindow: String { tr("quota.window.weekly_window") }
    public static var quotaWindowModelGroup: String { tr("quota.window.model_group") }

    public static var quotaClaudeNoNetwork: String { tr("quota.claude.no_network") }
    public static var quotaClaudeRateLimited: String { tr("quota.claude.rate_limited") }
    public static var quotaWindowFiveHour: String { tr("quota.window.five_hour") }
    public static var quotaWindowWeekly: String { tr("quota.window.weekly") }
    public static var quotaWindowOpusWeekly: String { tr("quota.window.opus_weekly") }
    public static var quotaWindowSonnetWeekly: String { tr("quota.window.sonnet_weekly") }

    public static var quotaNoReadOnlyNetwork: String { tr("quota.no_readonly_network") }
    public static var quotaCodexLocalSessionSnapshot: String { tr("quota.codex.local_session_snapshot") }
    public static var quotaCodexUnavailableFallback: String { tr("quota.codex.unavailable_fallback") }
    public static func quotaNoLocalSnapshot(_ problem: String) -> String { tr("quota.no_local_snapshot", problem) }
    public static var quotaWindowCurrent: String { tr("quota.window.current") }
    public static var quotaAdditionalModel: String { tr("quota.additional_model") }

    public static var quotaCursorCredentialsExpiredShort: String { tr("quota.cursor.credentials_expired_short") }
    public static var quotaCursorUnavailableFallback: String { tr("quota.cursor.unavailable_fallback") }
    public static var quotaWindowAccount: String { tr("quota.window.account") }
    public static var quotaWindowPlan: String { tr("quota.window.plan") }
    public static var quotaWindowGPT4: String { tr("quota.window.gpt4") }
    public static var quotaWindowGPT4o: String { tr("quota.window.gpt4o") }
    public static func quotaWindowNamed(_ name: String) -> String { tr("quota.window.named", name) }

    public static func quotaDevinNoEndpointNoCache(_ suffix: String) -> String { tr("quota.devin.no_endpoint_no_cache", suffix) }
    public static var quotaDevinUnlimitedPlan: String { tr("quota.devin.unlimited_plan") }
    public static var quotaWindowDaily: String { tr("quota.window.daily") }
    public static var quotaWindowWeeklyQuota: String { tr("quota.window.weekly_quota") }
    public static var quotaWindowACUBalance: String { tr("quota.window.acu_balance") }
    public static var quotaWindowExtraBalance: String { tr("quota.window.extra_balance") }
    public static func quotaDevinFreeModelNote(_ model: String) -> String { tr("quota.devin.free_model_note", model) }
    public static var quotaDevinSWEPromoNote: String { tr("quota.devin.swe_promo_note") }
    public static func quotaDevinPlanPrefix(_ plan: String) -> String { tr("quota.devin.plan_prefix", plan) }
    public static var quotaDevinNoPercentage: String { tr("quota.devin.no_percentage") }

    // MARK: - Clamshell
    public static var clamshellHelperInstallUnsupported: String { tr("clamshell.helper_install_unsupported") }
    public static var clamshellAppTerminatingDisarm: String { tr("clamshell.app_terminating_disarm") }
    public static var clamshellAppTerminatingBlock: String { tr("clamshell.app_terminating_block") }
    public static var clamshellLeaseExpiredDisarm: String { tr("clamshell.lease_expired_disarm") }
    public static var clamshellLeaseExpiredBlock: String { tr("clamshell.lease_expired_block") }
    public static func clamshellTemperatureDisarm(_ temperature: String) -> String { tr("clamshell.temperature_disarm", temperature) }
    public static var clamshellTemperatureBlock: String { tr("clamshell.temperature_block") }
    public static func clamshellBatteryDisarm(_ battery: Int) -> String { tr("clamshell.battery_disarm", Int64(battery)) }
    public static var clamshellBatteryBlock: String { tr("clamshell.battery_block") }
    public static var clamshellUserDisabled: String { tr("clamshell.user_disabled") }
    public static var clamshellCurrentlyOff: String { tr("clamshell.currently_off") }
    public static var clamshellArmedNormal: String { tr("clamshell.armed_normal") }
    public static var clamshellReadyToArm: String { tr("clamshell.ready_to_arm") }

    // MARK: - Clipboard
    public static func clipboardImageDimensionsSize(_ width: Int, _ height: Int, _ size: String) -> String {
        tr("clipboard.image_dimensions_size", Int64(width), Int64(height), size)
    }
    public static func clipboardImageSize(_ size: String) -> String { tr("clipboard.image_size", size) }

    // MARK: - AirPods High Stereo
    public static var airpodsBadgeOff: String { tr("airpods.badge.off") }
    public static var airpodsBadgeUnavailable: String { tr("airpods.badge.unavailable") }
    public static var airpodsBadgeStandardAudio: String { tr("airpods.badge.standard_audio") }
    public static var airpodsBadgeNoHeadset: String { tr("airpods.badge.no_headset") }
    public static var airpodsBadgeAwaitingReconnect: String { tr("airpods.badge.awaiting_reconnect") }
    public static var airpodsBadgeWaitingForPlayback: String { tr("airpods.badge.waiting_for_playback") }
    public static var airpodsBadgeWaitingForMic: String { tr("airpods.badge.waiting_for_mic") }
    public static var airpodsBadgePreparing: String { tr("airpods.badge.preparing") }
    public static var airpodsBadgeMicReady: String { tr("airpods.badge.mic_ready") }
    public static var airpodsBadgeHighStereo: String { tr("airpods.badge.high_stereo") }
    public static var airpodsBadgeLowStereo: String { tr("airpods.badge.low_stereo") }
    public static var airpodsBadgeMono: String { tr("airpods.badge.mono") }
    public static var airpodsBadgeTransitionFailed: String { tr("airpods.badge.transition_failed") }
    public static var airpodsBadgeBlockedByHID: String { tr("airpods.badge.blocked_by_hid") }
    public static var airpodsBadgePausedForIdle: String { tr("airpods.badge.paused_for_idle") }
    public static var airpodsBadgePausedForSleep: String { tr("airpods.badge.paused_for_sleep") }
    public static var airpodsBadgePausedForLock: String { tr("airpods.badge.paused_for_lock") }

    public static var airpodsDetailWaitingForPlayback: String { tr("airpods.detail.waiting_for_playback") }
    public static var airpodsDetailWaitingForMic: String { tr("airpods.detail.waiting_for_mic") }
    public static var airpodsDetailBlockedByHIDGeneric: String { tr("airpods.detail.blocked_by_hid_generic") }
    public static var airpodsListSeparator: String { tr("airpods.detail.list_separator") }
    public static func airpodsDetailBlockedByHIDNamed(_ names: String) -> String { tr("airpods.detail.blocked_by_hid_named", names) }
    public static var airpodsDetailDegraded: String { tr("airpods.detail.degraded") }
    public static var airpodsDetailTransitionFailed: String { tr("airpods.detail.transition_failed") }
    public static var airpodsDetailAwaitingReconnect: String { tr("airpods.detail.awaiting_reconnect") }

    // MARK: - Bluetooth Peripherals
    public static var bluetoothDefaultName: String { tr("bluetooth.default_name") }
    public static var bluetoothSubBatteryLeft: String { tr("bluetooth.sub_battery.left") }
    public static var bluetoothSubBatteryRight: String { tr("bluetooth.sub_battery.right") }
    public static var bluetoothSubBatteryCase: String { tr("bluetooth.sub_battery.case") }

    // MARK: - External Volumes
    public static var volumeDiskImageReadOnly: String { tr("volume.disk_image_readonly") }
    public static var volumeDiskImage: String { tr("volume.disk_image") }
    public static var volumeExternalUnknownSpeed: String { tr("volume.external_unknown_speed") }
    public static func volumeReadOnlyImageCapacity(_ capacity: String) -> String { tr("volume.readonly_image_capacity", capacity) }
    public static func volumeCountDrives(_ count: Int) -> String {
        tr(count == 1 ? "volume.count.drive_singular" : "volume.count.drives", Int64(count))
    }
    public static func volumeCountImages(_ count: Int) -> String {
        tr(count == 1 ? "volume.count.image_singular" : "volume.count.images", Int64(count))
    }
    public static var volumeSectionExternalDrives: String { tr("volume.section.external_drives") }
    public static var volumeSectionDiskImages: String { tr("volume.section.disk_images") }
    public static var volumeSectionDrivesAndImages: String { tr("volume.section.drives_and_images") }
    public static var volumeEjectIdentityChanged: String { tr("volume.eject.identity_changed") }
    public static var volumeProtocolThunderbolt5: String { tr("volume.protocol.thunderbolt5") }
    public static var volumeProtocolThunderboltUSB4: String { tr("volume.protocol.thunderbolt_usb4") }
    public static var volumeProtocolThunderbolt: String { tr("volume.protocol.thunderbolt") }
    public static var volumeProtocolSDCard: String { tr("volume.protocol.sd_card") }
    public static func volumeEjectBusy(_ name: String) -> String { tr("volume.eject.busy", name) }
    public static func volumeEjectPermission(_ name: String) -> String { tr("volume.eject.permission", name) }
    public static func volumeEjectDetail(_ name: String, _ detail: String) -> String { tr("volume.eject.detail", name, detail) }
    public static func volumeEjectGeneric(_ name: String) -> String { tr("volume.eject.generic", name) }

    // MARK: - Battery
    public static var batteryAlmostFull: String { tr("battery.almost_full") }
    public static func batteryDurationHoursMinutes(_ hours: Int, _ minutes: Int) -> String { tr("battery.duration.hours_minutes", Int64(hours), Int64(minutes)) }
    public static func batteryDurationHours(_ hours: Int) -> String { tr("battery.duration.hours", Int64(hours)) }
    public static func batteryDurationMinutes(_ minutes: Int) -> String { tr("battery.duration.minutes", Int64(minutes)) }
    public static var batteryFullyCharged: String { tr("battery.fully_charged") }
    public static func batteryTimeToFull(_ duration: String) -> String { tr("battery.time_to_full", duration) }
    public static var batteryCalculatingTimeToFull: String { tr("battery.calculating_time_to_full") }
    public static func batteryTimeRemaining(_ duration: String) -> String { tr("battery.time_remaining", duration) }

    // MARK: - Protection Indicator
    public static var protectionBadgeUnsupported: String { tr("protection.badge.unsupported") }
    public static var protectionBadgeNeedsAuth: String { tr("protection.badge.needs_auth") }
    public static var protectionBadgeReady: String { tr("protection.badge.ready") }
    public static var protectionBadgeActive: String { tr("protection.badge.active") }
    public static var protectionBadgeRestored: String { tr("protection.badge.restored") }
    public static var protectionBadgeError: String { tr("protection.badge.error") }

    public static var protectionErrorUnrecognizedAllowlist: String { tr("protection.error.unrecognized_allowlist") }
    public static var protectionErrorDuplicateAXEntry: String { tr("protection.error.duplicate_ax_entry") }
    public static var protectionErrorInvalidSnapshot: String { tr("protection.error.invalid_snapshot") }
    public static var protectionErrorUnrecognizedLiveActivity: String { tr("protection.error.unrecognized_live_activity") }
    public static var protectionErrorMissingControlCenterAuth: String { tr("protection.error.missing_control_center_auth") }
    public static var protectionErrorControlCenterPlistMissing: String { tr("protection.error.control_center_plist_missing") }
    public static var protectionErrorControlCenterReadFailed: String { tr("protection.error.control_center_read_failed") }
    public static var protectionErrorControlCenterWriteFailed: String { tr("protection.error.control_center_write_failed") }
    public static var protectionErrorMissingUniversalAccessAuth: String { tr("protection.error.missing_universal_access_auth") }
    public static var protectionErrorLiveActivityReadFailed: String { tr("protection.error.live_activity_read_failed") }
    public static var protectionErrorLiveActivityVerifyFailed: String { tr("protection.error.live_activity_verify_failed") }
    public static var protectionErrorLiveActivityUnsupported: String { tr("protection.error.live_activity_unsupported") }
    public static var protectionErrorUnknownVisibilityFormat: String { tr("protection.error.unknown_visibility_format") }
    public static var protectionErrorControlCenterVerifyFailed: String { tr("protection.error.control_center_verify_failed") }

    // MARK: - Updates
    public static var updateErrorInvalidReleasePayload: String { tr("update.error.invalid_release_payload") }
    public static func updateErrorUnsupportedTag(_ tag: String) -> String { tr("update.error.unsupported_tag", tag) }
    public static func updateErrorMissingAsset(_ arch: String) -> String { tr("update.error.missing_asset", arch) }
    public static var updateErrorMissingChecksumAsset: String { tr("update.error.missing_checksum_asset") }
    public static func updateErrorMissingChecksumEntry(_ fileName: String) -> String { tr("update.error.missing_checksum_entry", fileName) }
    public static var updateErrorMalformedChecksumFile: String { tr("update.error.malformed_checksum_file") }
    public static var updateErrorChecksumMismatch: String { tr("update.error.checksum_mismatch") }
    public static var updateErrorUnauthorized: String { tr("update.error.unauthorized") }
    public static var updateErrorReleaseNotFound: String { tr("update.error.release_not_found") }
    public static var updateErrorRateLimited: String { tr("update.error.rate_limited") }
    public static func updateErrorUnexpectedHTTPStatus(_ code: Int) -> String { tr("update.error.unexpected_http_status", Int64(code)) }
    public static var updateErrorNetworkFailure: String { tr("update.error.network_failure") }
    public static var updateErrorDownloadFailed: String { tr("update.error.download_failed") }
    public static var updateErrorInvalidToken: String { tr("update.error.invalid_token") }
    public static var updateErrorKeychainSaveFailed: String { tr("update.error.keychain_save_failed") }
    public static var updateErrorKeychainDeleteFailed: String { tr("update.error.keychain_delete_failed") }
    public static var updateErrorLocalFileSaveFailed: String { tr("update.error.local_file_save_failed") }
    public static var updateErrorReadOnlyVolume: String { tr("update.error.read_only_volume") }
    public static var updateErrorUnsafeInstallLocation: String { tr("update.error.unsafe_install_location") }
    public static var updateErrorUnknownBundleID: String { tr("update.error.unknown_bundle_id") }
    public static func updateErrorBundleIDMismatch(_ expected: String, _ actual: String) -> String { tr("update.error.bundle_id_mismatch", expected, actual) }
    public static var updateErrorMissingExecutable: String { tr("update.error.missing_executable") }
    public static var updateErrorInvalidCodeSignature: String { tr("update.error.invalid_code_signature") }
    public static var updateErrorExtractionFailed: String { tr("update.error.extraction_failed") }
    public static var updateErrorInstallFailedGeneric: String { tr("update.error.install_failed_generic") }
    public static func updateErrorInstallFailedDetail(_ detail: String) -> String { tr("update.error.install_failed_detail", detail) }

    // MARK: - USB-C
    public static var usbcHonestyNote: String { tr("usbc.honesty_note") }
    public static var usbcNotConnected: String { tr("usbc.not_connected") }
    public static var usbcMagSafeCharging: String { tr("usbc.magsafe_charging") }
    public static var usbcPDCharging: String { tr("usbc.pd_charging") }
    public static var usbcUnknownSpeed: String { tr("usbc.unknown_speed") }
    public static func usbcThunderboltUSB4Speed(_ speed: String) -> String { tr("usbc.thunderbolt_usb4_speed", speed) }
    public static var usbcSpeedNotReported: String { tr("usbc.speed_not_reported") }
    public static var usbcAbnormalSpeed: String { tr("usbc.abnormal_speed") }
    public static func usbcWarningLimitedHighSpeed(_ speed: String) -> String { tr("usbc.warning.limited_high_speed", speed) }
    public static var usbcWarningNoCapabilityEvidence: String { tr("usbc.warning.no_capability_evidence") }
    public static func usbcWarningUSB2Suspected(_ deviceLabel: String, _ evidenceNote: String) -> String {
        tr("usbc.warning.usb2_suspected", deviceLabel, evidenceNote)
    }
    public static var usbcVoltageNotReported: String { tr("usbc.voltage_not_reported") }
    public static var usbcCurrentNotReported: String { tr("usbc.current_not_reported") }
    public static var usbcPowerNotReported: String { tr("usbc.power_not_reported") }
    public static var usbcPD5AEMarker: String { tr("usbc.pd.emarker_5a") }
    public static var usbcPDLowPower: String { tr("usbc.pd.low_power") }
    public static var usbcPDAnnotationSeparator: String { tr("usbc.pd.annotation_separator") }
    public static func usbcPDSummaryAnnotated(_ base: String, _ annotations: String) -> String { tr("usbc.pd.summary_annotated", base, annotations) }

    public static var usbcDeviceExternalStorage: String { tr("usbc.device.external_storage") }
    public static var usbcDeviceDisplay: String { tr("usbc.device.display") }
    public static var usbcDeviceDock: String { tr("usbc.device.dock") }
    public static var usbcDeviceNetworkAdapter: String { tr("usbc.device.network_adapter") }
    public static var usbcDeviceHub: String { tr("usbc.device.hub") }
    public static var usbcDeviceCharger: String { tr("usbc.device.charger") }
    public static var usbcDeviceHID: String { tr("usbc.device.hid") }
    public static var usbcDeviceAudio: String { tr("usbc.device.audio") }
    public static var usbcDeviceOther: String { tr("usbc.device.other") }

    public static var usbcDefaultMagSafeCharger: String { tr("usbc.default_magsafe_charger") }
    public static var usbcDefaultUSBCharger: String { tr("usbc.default_usbc_charger") }
}
