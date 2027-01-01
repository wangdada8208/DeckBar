import Foundation

public enum DeckBarErrorFormatter {
    public enum Domain: Sendable {
        case display
        case telemetry
        case usbC
        case clamshell
        case power
        case agentQuota
        case general
    }

    public static func message(for error: Error, domain: Domain = .general) -> String {
        if let deckBarError = error as? DeckBarError,
           let description = deckBarError.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return description
        }

        if let localizedError = error as? any LocalizedError,
           let description = localizedError.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty,
           !isOpaqueFoundationMessage(description) {
            return description
        }

        let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !localized.isEmpty,
           !isOpaqueFoundationMessage(localized),
           containsChinese(localized) {
            return localized
        }

        return fallbackMessage(for: domain)
    }

    public static func backendNotConfiguredMessage(for domain: Domain) -> String {
        switch domain {
        case .display:
            return "显示器服务尚未配置，暂时无法控制显示器。"
        case .telemetry:
            return "系统监测服务尚未配置，暂时无法读取状态。"
        case .usbC:
            return "接口检测服务尚未配置，暂时无法读取 USB-C 端口信息。"
        case .clamshell:
            return "合盖运行助手服务尚未配置，请检查安装状态。"
        case .power:
            return "电源服务尚未配置，暂时无法管理防休眠状态。"
        case .agentQuota:
            return "额度检测服务尚未配置，暂时无法获取 Agent 额度。"
        case .general:
            return "相关系统服务尚未配置，请稍后重试。"
        }
    }

    public static func clamshellFailureMessage(_ rawMessage: String?, arming: Bool) -> String {
        let trimmed = rawMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, !isOpaqueFoundationMessage(trimmed), containsChinese(trimmed) {
            return trimmed
        }
        if arming {
            return "系统助手未响应合盖休眠请求，请重试检测或检查登录项授权。"
        }
        return "未能关闭合盖休眠保护，请重试检测或检查系统助手状态。"
    }

    public static func isClamshellApprovalRequiredError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let lowerDescription = error.localizedDescription.lowercased()
        return (nsError.domain == NSPOSIXErrorDomain && nsError.code == 1)
            || (nsError.domain == "SMAppServiceErrorDomain" && nsError.code == 1)
            || (nsError.domain == NSOSStatusErrorDomain && nsError.code == 1)
            || lowerDescription.contains("operation not permitted")
    }

    public static func clamshellInstallFailureMessage(for error: Error) -> String {
        if case let ClamshellHelperRegistrationError.reregistrationFailed(unregisterError, registerError) = error {
            let registerCode = (registerError as NSError).code
            if let unregisterError {
                let unregisterCode = (unregisterError as NSError).code
                return "重新注册合盖运行助手失败（注销错误码 \(unregisterCode)，注册错误码 \(registerCode)）。请在“系统设置 → 通用 → 登录项与扩展 → 允许在后台”中检查 DeckBar，或重启后重试。"
            }
            if isClamshellApprovalRequiredError(registerError) {
                return "重新注册合盖运行助手未生效（系统仍拒绝批准，错误码 \(registerCode)）。请在“系统设置 → 通用 → 登录项与扩展 → 允许在后台”中开启 DeckBar，或确认应用位于“应用程序”目录后重试。"
            }
            return "重新注册合盖运行助手失败（错误码 \(registerCode)）。请在“系统设置 → 通用 → 登录项与扩展 → 允许在后台”中检查 DeckBar，或重启后重试。"
        }
        if isClamshellApprovalRequiredError(error) {
            return "系统未允许注册合盖运行助手。请确认 DeckBar 位于“应用程序”目录，并在“系统设置 → 通用 → 登录项与扩展 → 允许在后台”中开启 DeckBar；如曾覆盖安装旧版，请重启或重置后台项后重试。"
        }
        if let deckBarError = error as? DeckBarError,
           let description = deckBarError.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return description
        }
        let code = (error as NSError).code
        return "合盖运行助手注册失败（错误码 \(code)）。请在“系统设置 → 通用 → 登录项与扩展 → 允许在后台”中检查 DeckBar，或重启后重试。"
    }

    public static func fallbackMessage(for domain: Domain) -> String {
        switch domain {
        case .display:
            return "外接显示器通讯暂时失败，未能读取最新状态，请重试。"
        case .telemetry:
            return "系统状态采样暂时失败，请稍后重试。"
        case .usbC:
            return "USB-C 接口信息读取失败，请重新扫描。"
        case .clamshell:
            return "系统助手未响应合盖休眠请求，请重试检测或检查登录项授权。"
        case .power:
            return "电源状态更新失败，请重试检测。"
        case .agentQuota:
            return "额度信息刷新失败，请稍后重试。"
        case .general:
            return "操作未能完成，请稍后重试。"
        }
    }

    private static func isOpaqueFoundationMessage(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("the operation couldn’t be completed")
            || lower.contains("the operation couldn't be completed")
            || lower.contains("error domain=")
            || lower.contains("deckbarerror")
            || lower.contains("nserror")
    }

    private static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
    }
}
