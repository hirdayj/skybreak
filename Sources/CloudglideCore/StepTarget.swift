import Foundation

/// What a step really lands on, read from the app itself: the control under a click, or what has the focus for a key.
/// The words here come from the screen. They can add a question, never take one away.
public struct StepTarget: Sendable, Equatable, Codable {
    public enum Read: String, Sendable, Codable {
        /// The app said what is there.
        case found
        /// The app doesn't say. A drawing, a game, a video.
        case nothing
        /// The app didn't answer, or answered with an error.
        case failed
    }

    public var read: Read
    /// As in the page lane: "button", "link", "textbox". See `AppRole`.
    public var role: String
    public var name: String
    /// The title and the text of the dialog it is in. Empty when it isn't in one.
    public var dialog: String
    /// The nearest thing around it that has a name.
    public var around: String
    /// A password field.
    public var secure: Bool
    /// A field for several lines.
    public var multiline: Bool
    public var hasText: Bool
    /// The window belongs to a file, or the field fills most of its window. Return makes a new line there.
    public var document: Bool
    /// Return presses this button, when what has the focus doesn't take it.
    public var defaultButton: String
    /// Where it is, in points on the screen.
    public var place: Rect2D?

    public init(
        read: Read = .found, role: String = "", name: String = "", dialog: String = "", around: String = "", secure: Bool = false, multiline: Bool = false,
        hasText: Bool = false, document: Bool = false, defaultButton: String = "", place: Rect2D? = nil
    ) {
        self.read = read
        self.role = role
        self.name = name
        self.dialog = dialog
        self.around = around
        self.secure = secure
        self.multiline = multiline
        self.hasText = hasText
        self.document = document
        self.defaultButton = defaultButton
        self.place = place
    }

    /// The same thing as before, though it may have moved a little. What is typed in it may differ.
    public func isSame(as other: StepTarget) -> Bool {
        guard read == .found, other.read == .found, role == other.role, name == other.name, dialog == other.dialog, secure == other.secure,
              defaultButton == other.defaultButton else { return false }
        guard let place, let old = other.place else { return place == nil && other.place == nil }
        return abs(place.x - old.x) <= 2 && abs(place.y - old.y) <= 2 && abs(place.width - old.width) <= 2 && abs(place.height - old.height) <= 2
    }
}

/// The names the page lane uses, for the names macOS uses. One set of words, so one set of rules.
public enum AppRole {
    public static func name(role: String, subrole: String = "") -> String {
        switch subrole {
        case "AXSecureTextField": return "textbox"
        case "AXSearchField": return "searchbox"
        case "AXSwitch", "AXToggle": return "switch"
        case "AXTabButton": return "tab"
        case "AXOutlineRow": return "treeitem"
        default: break
        }
        switch role {
        case "AXButton", "AXMenuButton", "AXPopUpButton", "AXDockItem", "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton": return "button"
        case "AXLink": return "link"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "radio"
        case "AXTab": return "tab"
        case "AXTextField", "AXTextArea", "AXSecureTextField": return "textbox"
        case "AXSearchField": return "searchbox"
        case "AXComboBox": return "combobox"
        case "AXSlider", "AXIncrementor", "AXStepper": return "slider"
        case "AXMenuItem", "AXMenuBarItem": return "menuitem"
        case "AXDisclosureTriangle": return "disclosure"
        case "AXRow": return "row"
        case "AXOutline", "AXTable", "AXList", "AXGrid", "AXBrowser", "AXColumn": return "list"
        case "AXCell": return "cell"
        case "AXStaticText": return "text"
        case "AXHeading": return "heading"
        case "AXImage": return "image"
        case "AXWebArea": return "page"
        case "AXLayoutArea", "AXLayoutItem", "AXScrollArea", "AXGroup", "AXSplitGroup", "AXWindow", "AXUnknown", "AXToolbar": return "area"
        default: return role.isEmpty ? "" : "area"
        }
    }

    /// Things that are read, chosen or opened, and named by what is in them.
    public static let content: Set<String> = ["row", "cell", "text", "heading", "image", "treeitem", "list", "area", "page", ""]
    public static let fields: Set<String> = ["textbox", "searchbox", "combobox"]

    /// A window, a sheet or a page's own box whose words say what its buttons do.
    public static func isDialog(role: String, subrole: String) -> Bool {
        role == "AXSheet" || role == "AXDialog" || ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(subrole)
    }
}

/// Judges a step by what it lands on. The rules are the page lane's, so they live there.
public protocol StepJudge: Sendable {
    func judge(_ step: StepToJudge) -> SafetyAssessment
}

public struct StepToJudge: Sendable {
    public var action: DesktopAction
    public var target: StepTarget
    /// Where something that is dragged ends up.
    public var dropsOn: StepTarget?
    public var app: String
    public var bundleID: String
    public var window: String
    /// The owner's own words.
    public var said: String
    /// What was typed on this line since the last Return.
    public var line: String
    /// The owner asked to send it, and nothing was sent yet.
    public var maySend: Bool
    /// By the model's words and the app alone.
    public var base: SafetyAssessment

    public init(
        action: DesktopAction, target: StepTarget, dropsOn: StepTarget? = nil, app: String = "", bundleID: String = "", window: String = "", said: String = "",
        line: String = "", maySend: Bool = false, base: SafetyAssessment
    ) {
        self.action = action
        self.target = target
        self.dropsOn = dropsOn
        self.app = app
        self.bundleID = bundleID
        self.window = window
        self.said = said
        self.line = line
        self.maySend = maySend
        self.base = base
    }
}
