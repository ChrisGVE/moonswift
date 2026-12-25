// File: Sources/MoonSwiftTUI/App/AppState.swift
// Location: MoonSwiftTUI/App/
// Role: Defines the single value-semantics application state that the
//       Elm-style reducer owns. Every mutable piece of UI truth lives here;
//       nothing else mutates anything (ARCHITECTURE.md §1, §4.2).
//       `AppState` is a `Sendable` struct so it can cross actor boundaries
//       safely under Swift 6 strict concurrency.
// Upstream: MoonSwiftCore (ProjectFile, SourceID, SourceState, Diagnostic,
//           LuaSourceFragment), AppEvent (HighlightSpan, ThemeToken, RunOutcome)
// Downstream: Reducer.swift (produces AppState), Renderer.swift (reads AppState)
//
// Picker state (PickerState): holds the tree-browse state while the picker
// modal is open. Populated by reducePickerKey when .pickerTreeReady arrives;
// cleared on save or cancel.
//
// Inc-8 additions (ARCHITECTURE.md §10.8):
//   FocusState gains four nvim cases; AppState gains conflictModal, diffView,
//   nvimFallbackNotedThisSession, and nvimPendingResize (debounce scratch).

import Foundation
import MoonSwiftCore
import RatatuiKit

// MARK: - PaneID

/// Identifies the focused pane (ARCHITECTURE.md §4.2, ux-spec.md §2.1).
///
/// The single focus token is held in `AppState.focus`. Only one pane or
/// modal receives keyboard input at a time.
public enum PaneID: Sendable, Equatable {
    case navigator
    case codePane
    case bottomPane
}

// MARK: - FocusState

/// The current focus: which pane is active and whether a modal overlay is open.
///
/// Modal states capture all keyboard input and overlay the pane system.
/// Only one modal may be open at a time; modals are stacked conceptually
/// but in P1 only one level of overlay exists.
///
/// The four P4 nvim cases are added in Inc-8 (ARCHITECTURE.md §10.8):
/// `reduceKey`'s exhaustive switch — no `default:` arm — forces handling of
/// every case in the same change-set as their reducer logic and tests.
public enum FocusState: Sendable, Equatable {
    /// One of the three panes holds focus; no modal is open.
    case pane(PaneID)
    /// The help overlay is visible.
    case helpOverlay
    /// The structured-file picker modal is open.
    case pickerModal
    /// The project-initialisation form is open.
    case initForm
    /// The Mock Environment add/edit form is open (F5.4); state in
    /// `AppState.mockFormState`.
    case mockForm
    /// The Lua-invocation form is open (F5.3); state in
    /// `AppState.invokeFormState`.
    case invokeForm

    // MARK: P4 nvim focus cases (ARCHITECTURE.md §10.4.3)

    /// The nvim embed grid is shown in the code pane and receives key input.
    ///
    /// `NvimPaneState` carries per-session state (attached rect, mode, modified
    /// flag) that is only meaningful while the pane is active — hence it lives
    /// here rather than as a top-level optional in `AppState`.
    case nvimPane(NvimPaneState)

    /// The nvim probe + attach sequence is in progress; a spinner is shown.
    case nvimSpawning

    /// The conflict-resolution modal is shown over the code pane.
    ///
    /// Key handling (`[r]/[o]/[d]/[c]`) is wired in Inc-9
    /// (ARCHITECTURE.md §10.8 Inc-9).
    case conflictModal(ConflictModalState)

    /// The side-by-side diff view is open.
    ///
    /// Key handling (scroll, `[c]ancel`) is wired in Inc-9
    /// (ARCHITECTURE.md §10.8 Inc-9).
    case diffView(DiffViewPhase)

    // MARK: P3 completion focus cases (F7a.2, ARCHITECTURE.md §4.7)

    /// The completion popup is open over the code pane (F7a.2, ux-spec §7.6).
    ///
    /// State is carried inline — items, selection, and scroll offset are small
    /// and only meaningful while the popup is open, the same rationale as
    /// `.nvimPane(NvimPaneState)`. Keeping it in the case (rather than a
    /// top-level optional on `AppState`) preserves the "state implies focus"
    /// invariant the modal switch relies on.
    case completionPopup(CompletionPopupState)

    /// The hover overlay is open (F7a.2, ux-spec §7.6).
    ///
    /// `HoverOverlayState.item` is `nil` for the no-doc case (UX-R3-01): the
    /// overlay STILL opens and renders the symbol name above
    /// `(no documentation available)` — `K` is never a silent no-op.
    case hoverOverlay(HoverOverlayState)
}

// MARK: - CompletionPopupState

/// State of the open completion popup (F7a.2, ux-spec §7.6).
///
/// `items` is the full list returned by the completion query (already capped by
/// the catalog); the renderer shows a scrolling window of at most
/// `completionPopupMaxVisible` rows around `selectedIndex`. Lives inline in
/// `FocusState.completionPopup`.
public struct CompletionPopupState: Sendable, Equatable {
    /// All items offered by the query, in catalog-then-live-mock order.
    public var items: [CompletionItem]
    /// The highlighted item (0-based index into `items`).
    public var selectedIndex: Int
    /// First visible item index — the renderer's scroll window starts here.
    public var scrollOffset: Int

    public init(items: [CompletionItem], selectedIndex: Int = 0, scrollOffset: Int = 0) {
        self.items = items
        self.selectedIndex = selectedIndex
        self.scrollOffset = scrollOffset
    }
}

// MARK: - HoverOverlayState

/// State of the open hover overlay (F7a.2, ux-spec §7.6).
///
/// `item` is `nil` when the symbol under the cursor resolves to no catalog
/// entry (UX-R3-01) — the overlay still opens and renders `symbolName` above the
/// dimmed `(no documentation available)` line. Lives inline in
/// `FocusState.hoverOverlay`.
public struct HoverOverlayState: Sendable, Equatable {
    /// The resolved completion item, or `nil` for the no-doc case (UX-R3-01).
    public var item: CompletionItem?
    /// The symbol name shown as the overlay title — used as the heading in the
    /// no-doc case, where `item` carries no label.
    public var symbolName: String
    /// Scroll offset (content lines) for doc strings that overflow the box.
    public var scrollOffset: Int

    public init(item: CompletionItem?, symbolName: String, scrollOffset: Int = 0) {
        self.item = item
        self.symbolName = symbolName
        self.scrollOffset = scrollOffset
    }
}

// MARK: - LaunchMode

/// How `moonswift` was invoked (ARCHITECTURE.md §4.2).
public enum LaunchMode: Sendable, Equatable {
    /// Opened a directory or the current working directory as a project.
    case project(URL)
    /// Opened a single `.lua` file directly (no project file needed).
    case quickFile(URL)
    /// No path argument — empty state, offering to create a project file.
    case empty
}

// MARK: - ProjectState

/// The load/validation state of the project file (ARCHITECTURE.md §4.2).
public enum ProjectState: Sendable, Equatable {
    /// No project file has been loaded (empty mode or loading in progress).
    case none
    /// The project file decoded and validated successfully.
    case loaded(ProjectFile, diagnostics: [Diagnostic])
    /// The project file exists but could not be decoded (TOML parse error).
    case malformed(Diagnostic)
    /// The project file decoded but specifies an unsupported Lua version. The
    /// project is read-only: its sources load, but run, lint and every change to
    /// moonswift.toml are off (ux-spec §3.7).
    case unsupportedVersion(ProjectFile)

    /// The decoded project file, whether or not its Lua version is supported.
    ///
    /// Use it to read the project. Code that runs, lints or saves must match
    /// `.loaded` instead.
    public var file: ProjectFile? {
        switch self {
        case .loaded(let file, _), .unsupportedVersion(let file): return file
        case .none, .malformed: return nil
        }
    }
}

// MARK: - RunState

/// The state of the most recent or active script run.
public enum RunState: Sendable {
    /// No run has been started this session.
    case idle
    /// A run is in progress. `id` disambiguates concurrent-run guards.
    case running(id: UUID, startedAt: Date)
    /// The last run completed.
    case completed(RunOutcome)
}

extension RunState: Equatable {
    public static func == (lhs: RunState, rhs: RunState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle):
            return true
        case (.running(let lid, _), .running(let rid, _)):
            return lid == rid
        case (.completed(let lo), .completed(let ro)):
            return lo == ro
        default:
            return false
        }
    }
}

// MARK: - LintState

/// The state of the lint engine and any in-progress lint.
public enum LintState: Sendable, Equatable {
    /// The lint engine has not yet been pre-warmed.
    case initializing
    /// The engine is ready; no lint is running.
    case idle
    /// A lint pass is running.
    case running
    /// The lint engine failed to start or crashed; message carries the reason.
    case failed(String)
}

// MARK: - CodePaneState

/// Scroll and cursor state for the code pane.
public struct CodePaneState: Sendable, Equatable {
    /// First visible line (0-based).
    public var scrollOffset: Int
    /// The line the cursor is on (0-based, for jump / highlight pulse).
    public var cursorLine: Int
    /// When non-nil, the code pane is showing a 500 ms highlight pulse on this
    /// line (posted after a diagnostic jump — ux-spec.md §3.5).
    public var jumpPulseLine: Int?
    /// Wall-clock deadline for the pulse. The tick handler clears the pulse
    /// only once this has passed — ticks may arrive earlier than 500 ms when a
    /// faster consumer (e.g. the 100 ms run tick) is also armed, and those
    /// early ticks must not end the animation (same pattern as
    /// `TransientMessage.expiry`).
    public var jumpPulseExpiry: Date?
    /// Gutter diagnostic marks by line (0-based fragment-relative lines).
    public var gutterMarks: [Int: GutterMark]
    /// Digit accumulator for the `:N<Enter>` jump command (ux-spec §2.3).
    ///
    /// `nil` = no active command entry. When the user types `:`, this is set to
    /// the empty string `""`. Each subsequent digit is appended. On `<Enter>`
    /// the accumulated string is parsed as the target line. On `<Esc>` or any
    /// non-digit (except `q` which shows a transient) the command is cancelled.
    public var colonCommand: String?
    /// Index of the currently selected diagnostic for `n`/`N` navigation
    /// (0-based into `BottomPaneState.diagnostics`). `nil` before first jump.
    ///
    /// Reset to `nil` whenever the active source changes so navigation restarts
    /// from the cursor position rather than an out-of-bounds index.
    public var diagnosticIndex: Int?
    /// The number of lines the displayed source had before a reload dropped it;
    /// `nil` when no reload is under way. Tells a text that got shorter from one
    /// that did not change (`moveCodePaneIntoSource`).
    var lineCountBeforeReload: Int?

    public init(
        scrollOffset: Int = 0,
        cursorLine: Int = 0,
        jumpPulseLine: Int? = nil,
        jumpPulseExpiry: Date? = nil,
        gutterMarks: [Int: GutterMark] = [:],
        colonCommand: String? = nil,
        diagnosticIndex: Int? = nil
    ) {
        self.scrollOffset = scrollOffset
        self.cursorLine = cursorLine
        self.jumpPulseLine = jumpPulseLine
        self.jumpPulseExpiry = jumpPulseExpiry
        self.gutterMarks = gutterMarks
        self.colonCommand = colonCommand
        self.diagnosticIndex = diagnosticIndex
    }
}

/// A gutter mark in the code pane gutter column.
///
/// Diagnostic marks (`error`, `warning`) come from lint/run. Breakpoint and
/// pause marks come from the F6.1 debugger. Precedence when two marks land on
/// the same line: debugger marks win; within diagnostics, error wins (ux-spec §6.6).
public enum GutterMark: Sendable, Equatable {
    case error
    case warning
    /// A user-set breakpoint (`●`, `error` token — ux-spec §6.6).
    case breakpoint
    /// Breakpoint AND current debug-pause location (`●`, `highlight_pulse` — ux-spec §6.6).
    case pausedBreakpoint
    /// Current debug-pause location without a breakpoint (`▶`, `highlight_pulse` — ux-spec §6.6).
    case debugPaused
}

// MARK: - BottomPaneState

/// The state of the bottom pane (tabs, output buffer, diagnostics).
public struct BottomPaneState: Sendable, Equatable {

    /// The active tab in the bottom pane.
    ///
    /// The `debug` tab is present only while a debug session is active
    /// (ux-spec §6.1); it auto-appears when `<C-g>` starts a debug run.
    public enum Tab: Sendable, Equatable {
        case output
        case diagnostics
        case debug
    }

    public var activeTab: Tab
    /// Output lines from the current/last run (capped at 1000 — ARCH §3c).
    public var outputBuffer: [String]
    /// Diagnostics shown in the Diagnostics tab: the merged display list the
    /// renderer reads. It is recomputed by the reducer's `remergeDiagnostics`
    /// helper from the three independent source fields below — never assigned
    /// directly — so the merge is uniform across every event that touches a
    /// source (F7b). Order: pre-pass, then luacheck, then LuaLS.
    public var diagnostics: [Diagnostic]
    /// The most recent luacheck batch (`.luacheck` source), held separately so a
    /// LuaLS push (or a syntax pre-pass) never drops it (F7b).
    public var luacheckDiagnostics: [Diagnostic]
    /// The most recent LuaLS-published diagnostics (`.luals` source), held
    /// separately so a luacheck pass never drops them (F7b).
    public var lualsDiagnostics: [Diagnostic]
    /// Diagnostic from the most recent syntax pre-pass (nil = clean).
    public var prePassDiagnostic: Diagnostic?
    /// Scroll position for the active tab (0 = top).
    public var scrollOffset: Int

    // MARK: Run tracking (ux-spec §6.3)

    /// 1-based counter incremented each time a run begins (session-scoped).
    ///
    /// The renderer formats this as `── Run N · HH:MM:SS ──`. Starts at 0
    /// (no run yet); first run sets it to 1 via the `startRun` helper.
    public var runNumber: Int

    /// Wall-clock timestamp when the most recent run started.
    ///
    /// Formatted as `HH:MM:SS` in the run header (ux-spec §6.3). `nil` when
    /// no run has been started this session.
    public var runStartTime: Date?

    public init(
        activeTab: Tab = .output,
        outputBuffer: [String] = [],
        diagnostics: [Diagnostic] = [],
        luacheckDiagnostics: [Diagnostic] = [],
        lualsDiagnostics: [Diagnostic] = [],
        prePassDiagnostic: Diagnostic? = nil,
        scrollOffset: Int = 0,
        runNumber: Int = 0,
        runStartTime: Date? = nil
    ) {
        self.activeTab = activeTab
        self.outputBuffer = outputBuffer
        self.diagnostics = diagnostics
        self.luacheckDiagnostics = luacheckDiagnostics
        self.lualsDiagnostics = lualsDiagnostics
        self.prePassDiagnostic = prePassDiagnostic
        self.scrollOffset = scrollOffset
        self.runNumber = runNumber
        self.runStartTime = runStartTime
    }

    // MARK: 1000-line FIFO bound (ux-spec §6.4)

    /// Append lines to the output buffer, enforcing the 1000-line FIFO cap.
    ///
    /// When overflow occurs the oldest lines are discarded and a notice line
    /// `[cleared — N lines discarded]` is inserted at the discard boundary
    /// (ux-spec §6.4 exact format). `N` equals the number of content lines
    /// actually removed (`excess + 1`) — one extra slot is freed to make room
    /// for the notice itself.
    mutating func appendOutputLines(_ lines: [String]) {
        outputBuffer.append(contentsOf: lines)
        let cap = 1_000
        if outputBuffer.count > cap {
            // `excess` = number of lines over the cap. We evict `excess + 1`
            // old content lines: `excess` to get to cap, plus 1 more to make
            // room for the notice. The notice then fills that slot, keeping
            // the total at exactly `cap`.
            let excess = outputBuffer.count - cap
            let evicted = excess + 1
            outputBuffer.removeFirst(evicted)
            // Insert the cleared notice at position 0 so it appears at the top
            // of the visible buffer (ux-spec §6.4 exact format). `evicted` is
            // the true count of removed content lines.
            let notice = "[cleared — \(evicted) lines discarded]"
            outputBuffer.insert(notice, at: 0)
        }
    }

    /// Clear the output buffer manually (C-l) and insert the `[cleared]` notice
    /// at the top of the fresh buffer (ux-spec §6.4).
    mutating func clearOutputWithNotice() {
        outputBuffer = ["[cleared]"]
        scrollOffset = 0
    }

    /// Record the start of a new run: increment the run counter and capture
    /// the start timestamp (ux-spec §6.3).
    mutating func startRun(at date: Date) {
        runNumber += 1
        runStartTime = date
    }
}

// MARK: - TransientMessage

/// A status-bar message, normally time-limited by an expiry date.
///
/// The TickSource is armed at 1.5 s while an *expiring* transient is active; on
/// each `.tick` the reducer checks whether the expiry has passed and clears it.
/// A message built with `init(persistentText:)` has no expiry (`expiry == nil`)
/// and stays until a reducer clears it explicitly — used for the nvim
/// write-block error, which must remain visible until the next `:w` or edit
/// rather than vanishing after the 1.5 s window (ux-spec §7.3).
public struct TransientMessage: Sendable, Equatable {
    public let text: String
    /// When the message auto-clears, or `nil` if it persists until a reducer
    /// clears it explicitly.
    public let expiry: Date?

    public init(text: String, duration: Duration = TickInterval.transientExpiry) {
        self.text = text
        let seconds =
            Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1e18
        self.expiry = Date(timeIntervalSinceNow: seconds)
    }

    /// A message with no expiry — it persists until a reducer clears it.
    public init(persistentText text: String) {
        self.text = text
        self.expiry = nil
    }
}

// MARK: - ThemeState

/// The resolved theme token table plus the terminal capability tier.
public struct ThemeState: Sendable, Equatable {

    /// The active color scheme name (e.g. `"default"`).
    public var name: String

    /// Terminal capability tier detected at startup.
    public var capability: ColorCapability

    /// Resolved color attributes for each semantic token.
    public var tokens: [ThemeToken: TokenStyle]

    public init(
        name: String = "default",
        capability: ColorCapability = .truecolor,
        tokens: [ThemeToken: TokenStyle] = [:]
    ) {
        self.name = name
        self.capability = capability
        self.tokens = tokens
    }
}

/// Terminal color capability.
public enum ColorCapability: Sendable, Equatable {
    case truecolor
    case color256
    case noColor
}

/// Resolved visual style for one theme token.
public struct TokenStyle: Sendable, Equatable {
    public let fg: TerminalColor?
    public let bg: TerminalColor?
    public let bold: Bool
    public let italic: Bool
    public let underline: Bool

    public init(
        fg: TerminalColor? = nil,
        bg: TerminalColor? = nil,
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false
    ) {
        self.fg = fg
        self.bg = bg
        self.bold = bold
        self.italic = italic
        self.underline = underline
    }
}

/// A terminal color — either true 24-bit RGB or an indexed 256-color value.
public enum TerminalColor: Sendable, Equatable {
    case rgb(UInt8, UInt8, UInt8)
    case index(UInt8)
}

// MARK: - NavigatorWidth / BottomPaneHeight

/// User-adjustable pane sizes (session-only in P1; ux-spec.md §1.3).
public struct PaneLayout: Sendable, Equatable {
    /// Navigator column width in cells. Clamped to [18, 30].
    public var navigatorWidth: Int
    /// Bottom pane height in rows. `nil` = derive from the 35% rule at render time.
    /// When set, clamped to [5, upperZoneMinusThree] by the layout engine.
    public var bottomPaneHeight: Int?

    // MARK: Navigator constants (ux-spec.md §1.3)

    /// Default navigator width in columns.
    public static let navigatorDefault = 18
    /// Minimum navigator width (hard lower bound).
    public static let navigatorMin = 18
    /// Maximum navigator width (hard upper cap).
    public static let navigatorMax = 30

    // MARK: Bottom pane constants (ux-spec.md §1.2, §1.3)

    /// Minimum bottom pane height in rows.
    public static let bottomPaneMin = 5
    /// Fallback bottom pane height when no override is set (used by the reducer
    /// when the user first presses `{`/`}` before a terminal size is known).
    public static let defaultBottomRows = 8
    /// Soft upper cap for `{`/`}` key adjustment stored in the reducer.
    /// The layout engine applies a tighter bound (usable − 3) at render time.
    public static let bottomPaneMaxRatio = 40

    public init(navigatorWidth: Int = navigatorDefault, bottomPaneHeight: Int? = nil) {
        self.navigatorWidth = navigatorWidth
        self.bottomPaneHeight = bottomPaneHeight
    }
}

// MARK: - NavigatorState

/// The navigator pane state: selection, filter, and spinner phase.
public struct NavigatorState: Sendable, Equatable {
    /// The currently selected row index (0-based) in the navigator listing.
    public var selectedIndex: Int
    /// Active inline filter text (nil = no filter active).
    public var filterText: String?
    /// Spinner animation phase (0-based, advanced on each .tick).
    public var spinnerPhase: Int
    /// `true` from the start of a load until the first tick, 100 ms later:
    /// loading rows show no spinner yet, so fast loads do not flicker
    /// (ux-spec §3.2, §4.1).
    public var spinnerDelayed: Bool

    // MARK: F5.4 Mock Environment section

    /// `true` when the navigator cursor is in the Mock Environment section
    /// (below the divider) rather than the source list. `j`/`k` cross the divider
    /// to flip this; the source selection (`selectedIndex`) is preserved while in
    /// the mock section so returning lands back where it left.
    public var inMockSection: Bool

    /// The cursor index within the Mock Environment section's SELECTABLE rows
    /// (declared values/functions — see `mockSelectableRows`). Only meaningful
    /// when `inMockSection` is true.
    public var mockSelectedIndex: Int

    public init(
        selectedIndex: Int = 0,
        filterText: String? = nil,
        spinnerPhase: Int = 0,
        spinnerDelayed: Bool = false,
        inMockSection: Bool = false,
        mockSelectedIndex: Int = 0
    ) {
        self.selectedIndex = selectedIndex
        self.filterText = filterText
        self.spinnerPhase = spinnerPhase
        self.spinnerDelayed = spinnerDelayed
        self.inMockSection = inMockSection
        self.mockSelectedIndex = mockSelectedIndex
    }
}

// MARK: - PickerState

/// The state of the structured-file picker modal (ux-spec.md §3.6).
///
/// Held as an Optional in AppState — non-nil only while the picker is open.
/// Populated by the reducer when .pickerTreeReady arrives, cleared on save or
/// cancel. The picker shows the parsed TreeValue of the selected structured file
/// as an interactive tree; users navigate to string fields and mark them for
/// persistence as FieldDesignation entries in moonswift.toml.
public struct PickerState: Sendable, Equatable {

    // MARK: Source identity

    /// The structured-file SourceID whose tree is being browsed.
    ///
    /// Used by the save path to determine which file's designations to update
    /// and by the renderer to label the picker header.
    public var sourceID: SourceID

    /// Human-readable file path for the picker title (e.g. "data/config.json").
    public var filePath: String

    // MARK: Tree content

    /// The decoded TreeValue for the file (root node).
    ///
    /// nil when the file failed to parse — in that case `parseError` is set.
    public var tree: PickerTree?

    /// When non-nil, the file could not be parsed. The picker shows
    /// "Cannot parse file: <parseError>" and nothing is markable (ux-spec §3.6).
    public var parseError: String?

    // MARK: Navigation

    /// The 0-based index of the currently focused row in the flattened visible
    /// row list produced by `PickerTree.visibleRows`.
    public var cursorRow: Int

    // MARK: Marks

    /// The set of normalized JSONPath strings the user has toggled ON in this
    /// session (added or kept). Pre-existing designations from the project file
    /// are populated here when the picker opens so they appear pre-marked.
    public var marks: Set<String>

    /// Normalized JSONPaths that were already saved in moonswift.toml before
    /// the picker opened. Used to determine whether the picker is dirty (any
    /// marks differ from the pre-existing set) and to style pre-existing marks
    /// in `keyword` color vs. newly-added marks in `added` color.
    public var preExistingMarks: Set<String>

    // MARK: Discard confirmation

    /// When true, the reducer has received Esc on a dirty picker and is waiting
    /// for the user to confirm discard with y/N (ux-spec §3.6).
    public var awaitingDiscardConfirmation: Bool

    // MARK: Computed

    /// True when the current marks differ from the marks that were pre-existing
    /// when the picker opened — i.e., the user has made unsaved changes.
    public var isDirty: Bool {
        marks != preExistingMarks
    }

    // MARK: Init

    public init(
        sourceID: SourceID,
        filePath: String,
        tree: PickerTree? = nil,
        parseError: String? = nil,
        cursorRow: Int = 0,
        marks: Set<String> = [],
        preExistingMarks: Set<String> = [],
        awaitingDiscardConfirmation: Bool = false
    ) {
        self.sourceID = sourceID
        self.filePath = filePath
        self.tree = tree
        self.parseError = parseError
        self.cursorRow = cursorRow
        self.marks = marks
        self.preExistingMarks = preExistingMarks
        self.awaitingDiscardConfirmation = awaitingDiscardConfirmation
    }
}

// MARK: - InitFormState

/// The state of the project-initialisation form modal (ux-spec §3.1).
///
/// Held as an Optional in AppState — non-nil only while the init form is open.
/// The form has two fields: Lua version (pre-filled "5.4") and source files
/// (multi-select of .lua/.json/.yaml/.toml files discovered in the cwd).
/// Opened when the user presses `i` in empty state; closed on confirm or Esc.
public struct InitFormState: Sendable, Equatable {

    // MARK: Focus within the form

    /// Which field currently has focus.
    public enum Field: Sendable, Equatable {
        /// Field 1: Lua version (read-only in P1, pre-filled "5.4").
        case luaVersion
        /// Field 2: Source files multi-select list.
        case sourceFiles
    }

    // MARK: Fields

    /// The Lua version field value. Pre-filled "5.4"; only valid P1 value.
    public var luaVersion: String

    /// All candidate files discovered in cwd (.lua / .json / .yaml / .toml).
    /// Populated by the `.scanProjectDirectory` effect result; empty while scanning.
    public var candidateFiles: [String]

    /// True while the file scan is still in flight.
    public var isScanning: Bool

    /// The set of selected candidate file paths (selected = will be added to project).
    public var selectedFiles: Set<String>

    // MARK: Navigation

    /// Which form field is currently focused.
    public var focusedField: Field

    /// Cursor index within the `candidateFiles` list (for the source-files field).
    public var fileListCursor: Int

    // MARK: Init

    public init(
        luaVersion: String = "5.4",
        candidateFiles: [String] = [],
        isScanning: Bool = true,
        selectedFiles: Set<String> = [],
        focusedField: Field = .luaVersion,
        fileListCursor: Int = 0
    ) {
        self.luaVersion = luaVersion
        self.candidateFiles = candidateFiles
        self.isScanning = isScanning
        self.selectedFiles = selectedFiles
        self.focusedField = focusedField
        self.fileListCursor = fileListCursor
    }
}

// MARK: - AppState

/// The entire mutable state of the MoonSwift TUI.
///
/// All fields live here; the reducer returns a new value on every event
/// (value semantics — no in-place mutation visible outside the reducer).
/// Nothing outside the reducer writes this struct (ARCHITECTURE.md §1, §4.2).
public struct AppState: Sendable {

    // MARK: Launch context

    /// How the binary was invoked (project, quick-file, or empty).
    public var launch: LaunchMode

    // MARK: Project

    /// Current project file state.
    public var project: ProjectState

    // MARK: Mock environment (F5.4)

    /// Declared mock definitions for the loaded project (from `ProjectFile.mocks`).
    /// Holds ONLY definitions — never engine value-state, which is read live via
    /// introspection into `mockLiveState` (DATA-01). Reset on each project load.
    public var mockStore: MockStore

    /// The most recent post-run introspection snapshot of live mock/global state,
    /// or `nil` before the first run / during the no-cache window (the navigator
    /// then shows `(run to populate live state)`, DATA-09).
    public var mockLiveState: MockLiveState?

    /// The Mock Environment add/edit form, or `nil` when closed (F5.4). Non-nil
    /// iff `focus == .mockForm`.
    public var mockFormState: MockFormState?

    /// `true` while awaiting `Delete this mock? [y/N]` confirmation (F5.4).
    public var mockDeletePending: Bool

    /// The Lua-invocation form, or `nil` when closed (F5.3). Non-nil iff
    /// `focus == .invokeForm`. Opened by `<Enter>` on a live function row in the
    /// Mock Environment section (ux-spec §7.5).
    public var invokeFormState: InvokeFormState?

    // MARK: Sources

    /// Per-source loading and content state, keyed by `SourceID`.
    public var sources: [SourceID: SourceState]

    /// Ordered list of source IDs for navigator rendering.
    /// Order matches the project file declaration order; new sources are
    /// appended as they load.
    public var navigatorOrder: [SourceID]

    // MARK: Selection

    /// The source currently displayed in the code pane. `nil` = no selection.
    public var selection: SourceID?

    // MARK: Pane state

    /// Code pane scroll, cursor, and gutter.
    public var codePane: CodePaneState

    /// Bottom pane tabs, output buffer, and diagnostics.
    public var bottomPane: BottomPaneState

    // MARK: Service state

    /// State of the most recent or active run.
    public var runState: RunState

    /// State of the lint engine.
    public var lintState: LintState

    // MARK: Highlight spans

    /// Tree-sitter highlight spans per loaded source.
    ///
    /// Entries are added by the reducer when it handles `.highlightReady`.
    /// The renderer reads only this copy — it never parses source text.
    /// Each source's spans are ordered by line.
    public var highlight: [SourceID: [HighlightSpan]]

    // MARK: Catalog availability

    /// Whether `luaswift.toml` is available in the running binary.
    /// Set after the one-shot startup probe (`.catalogProbed`).
    public var tomlModuleAvailable: Bool?

    /// Whether the one-time "lua-language-server not found" status note has
    /// already been shown this session (F7b). Latches on the first
    /// `.lualsUnavailable` so a reload does not re-nag.
    public var lualsUnavailableNoticeShown: Bool = false

    // MARK: Focus

    /// The current focus — which pane or modal receives keyboard input.
    public var focus: FocusState

    /// Scroll offset (in content lines) of the `?` help overlay. The overlay's
    /// keybinding list overflows its 60×20 box, so it scrolls (ux-spec §2.5).
    /// Reset to 0 each time the overlay opens; clamped to the valid range by the
    /// reducer (see `helpOverlayMaxScrollOffset`).
    public var helpScrollOffset: Int

    /// Symbol name of the in-flight `K`-hover query (F7a.2). Set when the code
    /// pane emits `Effect.queryHover`; read by `reduceHoverReady` to title the
    /// no-doc overlay (UX-R3-01) when the resolved `CompletionItem?` is `nil`.
    /// Empty between queries. Defaulted inline so the explicit init is untouched.
    public var hoverPendingSymbol: String = ""

    // MARK: Theme

    /// Resolved theme token table and capability tier.
    public var theme: ThemeState

    // MARK: Transient message

    /// Active status-bar transient message, or `nil` when none is showing.
    public var transient: TransientMessage?

    // MARK: Navigator

    /// Navigator selection and filter state.
    public var navigator: NavigatorState

    // MARK: Layout

    /// User-adjustable pane dimensions.
    public var paneLayout: PaneLayout

    // MARK: Picker modal

    /// Non-nil while the structured-file picker modal is open (ux-spec §3.6).
    ///
    /// The picker occupies the code-pane area and intercepts all keyboard input.
    /// Set when the user presses `m` on a structured-file navigator entry (after
    /// the tree loads via Effect.loadPickerTree); cleared on save or cancel.
    public var pickerState: PickerState?

    // MARK: Init form modal

    /// Non-nil while the project-init form is open (ux-spec §3.1).
    ///
    /// Opened in `LaunchMode.empty` when the user presses `i`. The form
    /// occupies the code-pane area. On confirm the project file is written and
    /// the app transitions to the loaded state.
    public var initFormState: InitFormState?

    // MARK: Nvim editing state (P4 F8b, ARCHITECTURE.md §10.4.4)

    /// Current rendered nvim cell grid. Non-nil while a nvim session is active
    /// and the first redraw batch has been applied. The renderer reads this
    /// independently of `FocusState`; it is top-level in `AppState` for that reason.
    public var nvimGrid: NvimGridState?

    /// Non-nil while the conflict-resolution modal is open.
    ///
    /// The modal's key handling (`[r]/[o]/[d]/[c]`) is wired in Inc-9
    /// (ARCHITECTURE.md §10.8 Inc-9). Set when `AppEvent.conflictDetected` arrives.
    public var conflictModal: ConflictModalState?

    /// Non-nil while the side-by-side diff view is open.
    ///
    /// The diff view's key handling is wired in Inc-9 (ARCHITECTURE.md §10.8 Inc-9).
    public var diffView: DiffViewState?

    /// The conflict modal state preserved while the diff view is open.
    ///
    /// Set when `[d]` transitions from `.conflictModal` to `.diffView(.building)`;
    /// cleared when `[c]` in the diff view restores focus to `.conflictModal`.
    /// Implements ARCHITECTURE.md §10.3d: diff-view `[c]` must return to the
    /// conflict modal with state preserved, not to an empty nvim pane (CR-022).
    public var pendingConflictModal: ConflictModalState?

    /// True once the one-time "nvim not found" fallback note has been posted this
    /// session. Prevents the transient from repeating on subsequent `nvimUnavailable`
    /// events (ARCHITECTURE.md §10.6 "One-time fallback note"; ux-spec §7.4 step 6).
    public var nvimFallbackNotedThisSession: Bool

    /// Pending terminal resize for nvim, held until the ~50 ms debounce expires.
    ///
    /// Set when a `.resize` event arrives while focus is `.nvimPane` or
    /// `.nvimSpawning`. The tick handler (armed at `TickInterval.nvimResize`)
    /// checks the deadline and emits `Effect.nvimResize` once the window passes,
    /// then clears this field (ARCHITECTURE.md §10.8 Inc-8 "nvimResize debounce").
    public var nvimPendingResize: TerminalSize?

    /// Deadline for the nvim-resize debounce; compared against `Date()` in the
    /// tick handler.
    public var nvimResizeDeadline: Date?

    /// Most recent terminal size received from `.resize` events.
    ///
    /// Updated by the reducer on every `.resize` event so it is available for
    /// computing `codePaneRect` when spawning nvim (Inc-8). Seeded to 80×24
    /// so the reducer always has a valid fallback before the first resize event.
    public var terminalSize: TerminalSize

    // MARK: Debug session state (P2 F6.1, ARCHITECTURE.md §10.9)

    /// Fragment-relative breakpoint lines (1-based) keyed by `SourceID`.
    ///
    /// Stored per-source so switching between sources preserves each set.
    /// The reducer stores breakpoints fragment-relative; the AppDriver translates
    /// them to engine lines via `lineOffset` when building the `debugRun` effect.
    public var breakpoints: [SourceID: Set<Int>]

    /// The opaque handle for the active debug session, or `nil` when no debug
    /// run is in progress (IMPL-02 / ARCH-04: only the ID, never the mailbox).
    public var activeDebugSessionID: DebugSessionID?

    /// The most recent snapshot from the active debug session. Updated on each
    /// `AppEvent.debugPaused`; cleared when the session ends (`debugFinished`).
    public var currentDebugSnapshot: DebugSnapshot?

    /// When `true`, the reducer is waiting for the user to confirm a debug
    /// restart (`Restart debug session? [y/N]` — ux-spec §7.2 precondition (c)).
    public var debugRestartPending: Bool

    /// When `true`, a debug run has been launched (`Effect.debugRun` emitted) but
    /// has not yet hit its first pause — so `activeDebugSessionID` is still nil.
    /// This flag closes that window: `tryRun` and `tryDebugRun` both treat it as
    /// "a debug session is live" so a second `<C-g>` cannot double-launch and a
    /// plain `r` cannot deadlock the engine (CR-001/CR-002). Cleared on the first
    /// pause (`applyPauseInspection`), on `debugFinished`, and on `x` stop.
    public var debugLaunchPending: Bool

    // MARK: Debug-tab inspection state (P2 F6.3, ux-spec §7.2)

    /// The retained last-pause snapshot, kept across a resume so the Debug tab
    /// can render §6.9 Case-2 ("VM running… (showing last pause)") with the prior
    /// frame data dimmed. Distinct from `currentDebugSnapshot`, which is `nil`
    /// whenever the VM is NOT paused: the pair lets the tab tell apart the three
    /// states — paused (`currentDebugSnapshot != nil`), Case-1 fresh-open
    /// (`lastPauseSnapshot == nil`), Case-2 after-pause (`lastPauseSnapshot != nil`).
    /// Cleared only when the session ends (`debugFinished` / `x` stop).
    public var lastPauseSnapshot: DebugSnapshot?

    /// The selected call-stack frame level (0 = current/innermost). `<Enter>` on
    /// a Call-Stack row sets this; the Locals/Upvalues sections then render
    /// `frameVars[debugSelectedFrame]` (pure UI nav, no engine re-entry — F6.3).
    /// Reset to 0 on every new pause.
    public var debugSelectedFrame: Int

    /// Row index of the Debug-tab selection cursor over the flattened row list
    /// (`buildDebugRows`). `j`/`k` move it; `<Enter>` acts on the row it lands on
    /// (select frame or toggle table expansion). Reset to 0 on every new pause.
    public var debugSelectedRow: Int

    /// The set of expanded inline-table value paths in the Debug tab. A path is
    /// the section tag + name chain (e.g. `local:t` / `local:t/child`), so the
    /// same key under Locals vs Globals never collides. `<Enter>` on an
    /// expandable value toggles membership. Cleared on every new pause.
    public var debugExpandedPaths: Set<String>

    /// `true` while a `g` globals capture is in flight (between the `g` press and
    /// the republished snapshot). Drives the `(globals pending…)` Globals-section
    /// line and the `[globals pending…]` status indicator (UX-R2-01). Cleared
    /// when the globals-bearing snapshot arrives, on resume, and on session end.
    public var debugGlobalsRequested: Bool

    // MARK: Initialiser

    /// Seed state: constructed by the AppDriver before the first `reduce` call.
    ///
    /// `sources` starts empty — they load asynchronously after `.appStarted`
    /// triggers `Effect.loadSources` (ARCHITECTURE.md §3a).
    public init(
        launch: LaunchMode = .empty,
        project: ProjectState = .none,
        mockStore: MockStore = .empty,
        mockLiveState: MockLiveState? = nil,
        mockFormState: MockFormState? = nil,
        mockDeletePending: Bool = false,
        invokeFormState: InvokeFormState? = nil,
        sources: [SourceID: SourceState] = [:],
        navigatorOrder: [SourceID] = [],
        selection: SourceID? = nil,
        codePane: CodePaneState = CodePaneState(),
        bottomPane: BottomPaneState = BottomPaneState(),
        runState: RunState = .idle,
        lintState: LintState = .initializing,
        highlight: [SourceID: [HighlightSpan]] = [:],
        tomlModuleAvailable: Bool? = nil,
        focus: FocusState = .pane(.navigator),
        helpScrollOffset: Int = 0,
        theme: ThemeState = ThemeState(),
        transient: TransientMessage? = nil,
        navigator: NavigatorState = NavigatorState(),
        paneLayout: PaneLayout = PaneLayout(),
        pickerState: PickerState? = nil,
        initFormState: InitFormState? = nil,
        nvimGrid: NvimGridState? = nil,
        conflictModal: ConflictModalState? = nil,
        diffView: DiffViewState? = nil,
        pendingConflictModal: ConflictModalState? = nil,
        nvimFallbackNotedThisSession: Bool = false,
        nvimPendingResize: TerminalSize? = nil,
        nvimResizeDeadline: Date? = nil,
        terminalSize: TerminalSize = TerminalSize(cols: 80, rows: 24),
        breakpoints: [SourceID: Set<Int>] = [:],
        activeDebugSessionID: DebugSessionID? = nil,
        currentDebugSnapshot: DebugSnapshot? = nil,
        debugRestartPending: Bool = false,
        debugLaunchPending: Bool = false,
        lastPauseSnapshot: DebugSnapshot? = nil,
        debugSelectedFrame: Int = 0,
        debugSelectedRow: Int = 0,
        debugExpandedPaths: Set<String> = [],
        debugGlobalsRequested: Bool = false
    ) {
        self.launch = launch
        self.project = project
        self.mockStore = mockStore
        self.mockLiveState = mockLiveState
        self.mockFormState = mockFormState
        self.mockDeletePending = mockDeletePending
        self.invokeFormState = invokeFormState
        self.sources = sources
        self.navigatorOrder = navigatorOrder
        self.selection = selection
        self.codePane = codePane
        self.bottomPane = bottomPane
        self.runState = runState
        self.lintState = lintState
        self.highlight = highlight
        self.tomlModuleAvailable = tomlModuleAvailable
        self.focus = focus
        self.helpScrollOffset = helpScrollOffset
        self.theme = theme
        self.transient = transient
        self.navigator = navigator
        self.paneLayout = paneLayout
        self.pickerState = pickerState
        self.initFormState = initFormState
        self.nvimGrid = nvimGrid
        self.conflictModal = conflictModal
        self.diffView = diffView
        self.pendingConflictModal = pendingConflictModal
        self.nvimFallbackNotedThisSession = nvimFallbackNotedThisSession
        self.nvimPendingResize = nvimPendingResize
        self.nvimResizeDeadline = nvimResizeDeadline
        self.terminalSize = terminalSize
        self.breakpoints = breakpoints
        self.activeDebugSessionID = activeDebugSessionID
        self.currentDebugSnapshot = currentDebugSnapshot
        self.debugRestartPending = debugRestartPending
        self.debugLaunchPending = debugLaunchPending
        self.lastPauseSnapshot = lastPauseSnapshot
        self.debugSelectedFrame = debugSelectedFrame
        self.debugSelectedRow = debugSelectedRow
        self.debugExpandedPaths = debugExpandedPaths
        self.debugGlobalsRequested = debugGlobalsRequested
    }
}
