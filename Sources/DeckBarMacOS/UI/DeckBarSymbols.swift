#if os(macOS)
import Foundation

enum DeckBarSymbols {
    static let appMenuBar = "menubar.rectangle"
    static let help = "questionmark.circle"
    static let settings = "gearshape"
    static let power = "power"
    static let back = "chevron.left"
    static let forward = "chevron.right"
    static let close = "xmark"
    static let terminate = "xmark.circle.fill"
    static let processFallback = "terminal"
    static let refresh = "arrow.clockwise"
    static let update = "arrow.triangle.2.circlepath"
    static let updateInProgress = "arrow.triangle.2.circlepath.circle.fill"
    static let updateAvailable = "sparkles"
    static let download = "arrow.down.circle.fill"
    static let verified = "checkmark.shield.fill"
    static let checkmark = "checkmark"
    static let checkmarkCircle = "checkmark.circle.fill"
    static let warning = "exclamationmark.triangle"
    static let warningFill = "exclamationmark.triangle.fill"
    static let info = "info.circle"
    static let key = "key.fill"
    static let lock = "lock.fill"

    static let display = "display"
    static let displayWarning = "display.trianglebadge.exclamationmark"
    static let laptop = "laptopcomputer"
    static let laptopClosed = "laptopcomputer.slash"
    static let sleepDisplays = "moon.stars.fill"
    static let keepAwakeOff = "moon.zzz"
    static let brightness = "sun.max.fill"
    static let externalOnly = "rectangle.fill.on.rectangle.fill"
    static let speaker = "speaker.wave.2.fill"
    static let speakerMuted = "speaker.slash.fill"

    static let cpu = "cpu"
    static let memory = "memorychip"
    static let network = "network"
    static let disk = "internaldrive"
    static let diskRead = "arrow.down.doc"
    static let diskWrite = "arrow.up.doc"
    static let downloadArrow = "arrow.down"
    static let uploadArrow = "arrow.up"
    static let temperature = "thermometer.medium"
    static let fan = "fan"
    static let bolt = "bolt.fill"
    static let waveform = "waveform.path.ecg"

    static let ports = "cable.connector"
    static let speed = "bolt.horizontal"
    static let video = "video"
    static let externalDrive = "externaldrive"
    static let diskImage = "opticaldiscdrive"
    static let dock = "rectangle.on.rectangle"
    static let eject = "eject.fill"
    static let mouse = "computermouse"
    static let keyboard = "keyboard"
    static let trackpad = "rectangle.and.hand.point.up.left"
    static let airpodsPro = "airpodspro"
    static let headphones = "headphones"
    static let gamepad = "gamecontroller"
    static let bluetoothDevice = "dot.radiowaves.left.and.right"
    static let battery0 = "battery.0"
    static let scroll = "arrow.up.and.down"
    static let accessibility = "hand.raised"

    static let clipboard = "doc.on.clipboard"
    static let pin = "pin"
    static let pinFill = "pin.fill"
    static let trash = "trash"
    static let search = "magnifyingglass"
    static let pauseCircle = "pause.circle"
    static let playCircle = "play.circle"
    static let photo = "photo"

    static let quota = "brain.head.profile"
    static let menuBarHintArrow = "arrowtriangle.up.fill"

    static let battery100 = "battery.100"
    static let battery75 = "battery.75"
    static let battery50 = "battery.50"
    static let battery25 = "battery.25"

    static let all: [String] = [
        appMenuBar,
        help,
        settings,
        power,
        back,
        forward,
        close,
        terminate,
        processFallback,
        refresh,
        update,
        updateInProgress,
        updateAvailable,
        download,
        verified,
        checkmark,
        checkmarkCircle,
        warning,
        warningFill,
        info,
        key,
        lock,
        display,
        displayWarning,
        laptop,
        laptopClosed,
        sleepDisplays,
        keepAwakeOff,
        brightness,
        externalOnly,
        speaker,
        speakerMuted,
        cpu,
        memory,
        network,
        disk,
        diskRead,
        diskWrite,
        downloadArrow,
        uploadArrow,
        temperature,
        fan,
        bolt,
        waveform,
        ports,
        speed,
        video,
        externalDrive,
        diskImage,
        dock,
        eject,
        mouse,
        keyboard,
        trackpad,
        headphones,
        airpodsPro,
        gamepad,
        bluetoothDevice,
        battery0,
        scroll,
        accessibility,
        clipboard,
        pin,
        pinFill,
        trash,
        search,
        pauseCircle,
        playCircle,
        photo,
        quota,
        menuBarHintArrow,
        battery100,
        battery75,
        battery50,
        battery25
    ]
}
#endif
