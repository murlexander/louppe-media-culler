/// The setting that makes a camera share its photos over USB, for each maker, in the words of its menu.
struct CameraGuide: Identifiable {
    struct Mode { let setting, value: String }

    let name: String
    /// Their numbers on USB.
    var makers: Set<Int> = []
    /// Nil when there is nothing to set.
    var mode: Mode?
    var note: String?
    var id: String { name }

    // Checked against the makers' manuals in December 2026.
    static let all = [
        CameraGuide(name: "Canon", makers: [0x04A9], mode: Mode(setting: "Choose USB Connection App", value: "Photo Import/Remote Control")),
        CameraGuide(name: "DJI", makers: [0x2CA3], mode: Mode(setting: "USB Mode", value: "Transfer File")),
        CameraGuide(name: "Fujifilm", makers: [0x04CB], mode: Mode(setting: "Connection Mode", value: "USB Card Reader"), note: "USB Power Supply/Comm Setting: Power Supply Off/Comm On"),
        CameraGuide(name: "GoPro", makers: [0x2672], mode: Mode(setting: "USB Connection", value: "MTP")),
        CameraGuide(name: "Hasselblad", mode: Mode(setting: "USB Mode", value: "Mass Storage")),
        CameraGuide(name: "Insta360", makers: [0x2E1A], mode: Mode(setting: "USB Mode", value: "File Transfer")),
        CameraGuide(name: "Leica", makers: [0x1A98], mode: Mode(setting: "USB Mode", value: "PTP"), note: "Then turn the camera off and on."),
        CameraGuide(name: "Nikon", makers: [0x04B0], mode: Mode(setting: "USB Data Connection", value: "MTP/PTP")),
        CameraGuide(name: "OM System", makers: [0x33A2, 0x07B4], mode: Mode(setting: "USB Mode", value: "Storage")),
        CameraGuide(name: "Panasonic", makers: [0x04DA], mode: Mode(setting: "USB Mode", value: "PC(Storage)")),
        CameraGuide(name: "Pentax", mode: Mode(setting: "USB Connection", value: "MSC")),
        CameraGuide(name: "Ricoh GR", note: "Nothing to set"),
        CameraGuide(name: "Sigma", makers: [0x1003], mode: Mode(setting: "USB Mode", value: "Mass Storage")),
        CameraGuide(name: "Sony", makers: [0x054C], mode: Mode(setting: "USB Connection Mode", value: "Mass Storage (MSC)"), note: "If it still does not show, USB Power Supply: Off"),
    ]

    /// Some Leica cameras carry the number of Panasonic, who builds them.
    static func find(_ maker: Int, _ name: String) -> CameraGuide? {
        all.first { name.lowercased().hasPrefix($0.name.lowercased()) } ?? all.first { $0.makers.contains(maker) }
    }
}
