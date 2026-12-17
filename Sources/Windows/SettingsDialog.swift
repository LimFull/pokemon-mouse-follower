// The settings window, Windows edition (design/windows-port.md W8):
// programmatic Win32 controls mirroring macOS SettingsWindow.swift — animated
// character preview with prev/next/random, the four sliders, the alt-color/
// shadow/launch toggles, and a Windows-only language picker (W10). uiScale is
// omitted: the system DPI plays its role. The raising panel arrives in Phase 5.

import WinSDK
import Foundation

// MARK: - control IDs
private let idCombo: Int32 = 100
private let idSliderBase: Int32 = 110    // + tag (0 gap, 1 speed, 2 size, 3 sleep)
private let idValueBase: Int32 = 120
private let idAltColor: Int32 = 130
private let idShadow: Int32 = 131
private let idLaunch: Int32 = 132
private let idRaising: Int32 = 133
private let idCharLabel: Int32 = 134
private let idRaisingIcon: Int32 = 135
private let idHideCapture: Int32 = 136
private let idPauseHotkey: Int32 = 137
private let idRaisingHotkey: Int32 = 138
private let idLanguage: Int32 = 140
private let idPrev: Int32 = 150
private let idNext: Int32 = 151
private let idRandom: Int32 = 152

private let kWM_COMMAND: UINT = 0x0111
private let kWM_HSCROLL: UINT = 0x0114
private let kWM_SETFONT: UINT = 0x0030
private let kWM_TIMER: UINT = 0x0113
private let kWM_PAINT: UINT = 0x000F
private let kWM_CLOSE: UINT = 0x0010
private let kWM_DESTROY: UINT = 0x0002
private let kBM_GETCHECK: UINT = 0x00F0
private let kBM_SETCHECK: UINT = 0x00F1
private let kCB_ADDSTRING: UINT = 0x0143
private let kCB_GETCURSEL: UINT = 0x0147
private let kCB_SETCURSEL: UINT = 0x014E
private let kTBM_GETPOS: UINT = 0x0400
private let kTBM_SETPOS: UINT = 0x0405
private let kTBM_SETRANGEMIN: UINT = 0x0407
private let kTBM_SETRANGEMAX: UINT = 0x0408
private let kCBN_SELCHANGE: UInt32 = 1

private func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }

@discardableResult
private func send(_ h: HWND?, _ m: UINT, _ w: WPARAM = 0, _ l: LPARAM = 0) -> LRESULT {
    SendMessageW(h, m, w, l)
}

@discardableResult
private func sendString(_ h: HWND?, _ m: UINT, _ w: WPARAM, _ s: String) -> LRESULT {
    wide(s).withUnsafeBufferPointer {
        SendMessageW(h, m, w, LPARAM(Int(bitPattern: UnsafeRawPointer($0.baseAddress!))))
    }
}

// comctl32 must be loaded before "msctls_trackbar32" can be created.
private let comctlLoaded: Bool = {
    "comctl32.dll".withCString(encodedAs: UTF16.self) { LoadLibraryW($0) } != nil
}()

private let settingsClassName = wide("PMFSettings")
private let previewClassName = wide("PMFSettingsPreview")
private var settingsClassRegistered = false

private let kWM_CTLCOLORSTATIC: UINT = 0x0138

// Hotkey recorder control (a custom-class child window, like the preview).
private let hotkeyClassName = wide("PMFHotkeyRec")
private let kWM_KEYDOWN: UINT = 0x0100
private let kWM_SYSKEYDOWN: UINT = 0x0104
private let kWM_SETFOCUS: UINT = 0x0007
private let kWM_KILLFOCUS: UINT = 0x0008
private let kWM_LBUTTONDOWN: UINT = 0x0201
private let kWM_ERASEBKGND: UINT = 0x0014
private let kMOD_ALT = 0x0001, kMOD_CONTROL = 0x0002, kMOD_SHIFT = 0x0004, kMOD_WIN = 0x0008
private let kCOLOR_WINDOW: Int32 = 5, kCOLOR_WINDOWTEXT: Int32 = 8
private let kCOLOR_HIGHLIGHT: Int32 = 13, kCOLOR_GRAYTEXT: Int32 = 17
private let kDT_CENTERED: UINT = 0x0025   // DT_CENTER | DT_VCENTER | DT_SINGLELINE

private func hotkeyRecWndProc(_ hwnd: HWND?, _ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    guard let dlg = SettingsDialog.shared else { return DefWindowProcW(hwnd, msg, wParam, lParam) }
    switch msg {
    case kWM_PAINT:
        dlg.paintHotkey(hwnd)
        return 0
    case kWM_ERASEBKGND:
        return 1   // fully repainted in WM_PAINT; skip to avoid flicker
    case kWM_LBUTTONDOWN:
        SetFocus(hwnd)
        dlg.startHotkeyRecording(GetDlgCtrlID(hwnd))
        return 0
    case kWM_SETFOCUS:
        InvalidateRect(hwnd, nil, true)
        return 0
    case kWM_KILLFOCUS:
        dlg.cancelHotkeyRecording(GetDlgCtrlID(hwnd))
        InvalidateRect(hwnd, nil, true)
        return 0
    case kWM_KEYDOWN, kWM_SYSKEYDOWN:
        dlg.hotkeyKeyDown(Int(wParam))
        return 0
    default:
        return DefWindowProcW(hwnd, msg, wParam, lParam)
    }
}

private func settingsWndProc(_ hwnd: HWND?, _ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    guard let dlg = SettingsDialog.shared else { return DefWindowProcW(hwnd, msg, wParam, lParam) }
    switch msg {
    case kWM_COMMAND:
        let id = Int32(wParam & 0xFFFF)
        if dlg.panel?.handleCommand(id) == true { return 0 }
        dlg.handleCommand(id: id, code: UInt32((wParam >> 16) & 0xFFFF))
        return 0
    case kWM_HSCROLL:
        if let bar = HWND(bitPattern: UInt(bitPattern: Int(lParam))) {
            if dlg.panel?.handleHScroll(bar) == true { return 0 }
            dlg.handleSlider(bar)
        }
        return 0
    case kWM_TIMER:
        if wParam == 2 { dlg.panel?.secondTick() } else { dlg.tickPreview() }
        return 0
    case kWM_CTLCOLORSTATIC:
        // Labels sit on the white dialog background, not the default gray.
        // (wParam carries the HDC; convert via bit pattern — handle values can
        // exceed Int.max as unsigned, so Int(wParam) would trap.)
        if let hdc = HDC(bitPattern: UInt(wParam)) {
            SetBkMode(hdc, TRANSPARENT)
        }
        if let brush = GetSysColorBrush(COLOR_WINDOW) {
            return LRESULT(Int(bitPattern: UnsafeRawPointer(brush)))
        }
        return DefWindowProcW(hwnd, msg, wParam, lParam)
    case kWM_CLOSE:
        DestroyWindow(hwnd)
        return 0
    case kWM_DESTROY:
        KillTimer(hwnd, 1)
        KillTimer(hwnd, 2)
        if let observer = dlg.raisingObserver {
            NotificationCenter.default.removeObserver(observer)
            dlg.raisingObserver = nil
        }
        dlg.panel = nil
        SettingsDialog.shared = nil
        return 0
    default:
        return DefWindowProcW(hwnd, msg, wParam, lParam)
    }
}

private func previewWndProc(_ hwnd: HWND?, _ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    if msg == kWM_PAINT, let dlg = SettingsDialog.shared {
        dlg.paintPreview(hwnd)
        return 0
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam)
}

// MARK: - dialog
final class SettingsDialog {
    static var shared: SettingsDialog?
    /// Wired by main: reload the live follower after character/alt-color edits.
    static var onCharacterChanged: (() -> Void)?

    static func show() {
        if let dlg = shared {
            ShowWindow(dlg.hwnd, SW_SHOW)
            SetForegroundWindow(dlg.hwnd)
        } else {
            shared = SettingsDialog()
        }
    }

    private(set) var hwnd: HWND?
    private var controls: [Int32: HWND] = [:]
    private var previewHwnd: HWND?
    private var hotkeyHwnd: HWND?
    private var raisingHotkeyHwnd: HWND?
    private var hotkeyRecordingId: Int32 = 0   // control id being recorded (0 = none)
    private var font: HFONT?
    private var smallFont: HFONT?
    private var monoFont: HFONT?
    private var k: Double = 1   // DPI scale (96 = 1x)
    /// The raising panel on the right (nil while raising mode is off).
    var panel: RaisingPanelWin?
    /// Raising mode can flip on outside this dialog (picking a starter in
    /// the standalone raising window) — keep the checkbox and layout in step.
    var raisingObserver: NSObjectProtocol?

    // Preview animation state (idle-down frames of the selected character).
    private var previewFrames: [RGBABuffer] = []
    private var previewIndex = 0

    fileprivate init() {
        _ = comctlLoaded
        if !settingsClassRegistered {
            var wc = WNDCLASSW()
            wc.lpfnWndProc = { settingsWndProc($0, $1, $2, $3) }
            wc.hInstance = GetModuleHandleW(nil)
            wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
            wc.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))
            settingsClassName.withUnsafeBufferPointer { wc.lpszClassName = $0.baseAddress }
            RegisterClassW(&wc)
            var pc = WNDCLASSW()
            pc.lpfnWndProc = { previewWndProc($0, $1, $2, $3) }
            pc.hInstance = GetModuleHandleW(nil)
            previewClassName.withUnsafeBufferPointer { pc.lpszClassName = $0.baseAddress }
            RegisterClassW(&pc)
            var hc = WNDCLASSW()
            hc.lpfnWndProc = { hotkeyRecWndProc($0, $1, $2, $3) }
            hc.hInstance = GetModuleHandleW(nil)
            hc.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32649))   // IDC_HAND
            hotkeyClassName.withUnsafeBufferPointer { hc.lpszClassName = $0.baseAddress }
            RegisterClassW(&hc)
            settingsClassRegistered = true
        }

        let style = DWORD(WS_CAPTION | WS_SYSMENU)   // fixed-size dialog window
        hwnd = settingsClassName.withUnsafeBufferPointer { cls in
            wide(L("settings.window.title")).withUnsafeBufferPointer { title in
                CreateWindowExW(0, cls.baseAddress, title.baseAddress, style,
                                Int32(CW_USEDEFAULT), Int32(CW_USEDEFAULT), 100, 100,
                                nil, nil, GetModuleHandleW(nil), nil)
            }
        }
        guard let hwnd else { return }
        k = Double(GetDpiForWindow(hwnd)) / 96.0
        font = makeFont(13)
        smallFont = makeFont(11)
        monoFont = makeMonoFont(11)
        buildControls()
        updateModeVisibility()
        applyWindowSize()
        reloadPreview()
        raisingObserver = NotificationCenter.default.addObserver(
            forName: .raisingChanged, object: nil, queue: nil) { _ in
            SettingsDialog.shared?.syncRaisingMode()
        }
        SetTimer(hwnd, 1, 150, nil)
        SetTimer(hwnd, 2, 1000, nil)   // raising panel: battle/fainted refresh
        ShowWindow(hwnd, SW_SHOW)
        SetForegroundWindow(hwnd)
    }

    /// Sync the checkbox + mode layout when the setting changed elsewhere;
    /// a no-op when this dialog's own toggle was the source.
    func syncRaisingMode() {
        let on = AppSettings.shared.raisingMode
        guard (send(controls[idRaising], kBM_GETCHECK) == 1) != on else { return }
        send(controls[idRaising], kBM_SETCHECK, on ? 1 : 0)
        updateModeVisibility()
    }

    /// Show/hide the character-picker block and the raising panel per the
    /// raising-mode setting (macOS updateModeVisibility + panel host mirror).
    func updateModeVisibility() {
        let raising = AppSettings.shared.raisingMode
        for id in [idCombo, idPrev, idNext, idRandom, idCharLabel] {
            ShowWindow(controls[id], raising ? SW_HIDE : SW_SHOW)
        }
        ShowWindow(previewHwnd, raising ? SW_HIDE : SW_SHOW)
        if raising {
            if panel == nil, let hwnd {
                let p = RaisingPanelWin(parent: hwnd, k: k, font: font,
                                        smallFont: smallFont, monoFont: monoFont)
                p.onContentChanged = { [weak self] in self?.applyWindowSize() }
                panel = p
            }
        } else {
            panel = nil   // deinit tears the child controls down
        }
        applyWindowSize()
    }

    /// Window sized to its content: the base column, widened by the panel and
    /// stretched to the taller of the two in raising mode.
    private func applyWindowSize() {
        let raising = AppSettings.shared.raisingMode && panel != nil
        let width = raising ? RaisingPanelWin.panelX + 320 : 400
        let height = raising ? max(contentHeight, panel?.contentHeight ?? 0) : contentHeight
        var rc = RECT(left: 0, top: 0, right: px(width), bottom: px(height))
        AdjustWindowRect(&rc, DWORD(WS_CAPTION | WS_SYSMENU), false)
        SetWindowPos(hwnd, nil, 0, 0, rc.right - rc.left, rc.bottom - rc.top,
                     UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE))
        InvalidateRect(hwnd, nil, true)
    }

    private func px(_ v: Double) -> Int32 { Int32((v * k).rounded()) }

    private func makeFont(_ size: Double) -> HFONT? {
        let name = wide("Segoe UI")
        let height: Int32 = -px(size)
        return name.withUnsafeBufferPointer { buf -> HFONT? in
            CreateFontW(height, 0, 0, 0, 400, 0, 0, 0,
                        DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY),
                        DWORD(DEFAULT_PITCH), buf.baseAddress)
        }
    }

    private func makeMonoFont(_ size: Double) -> HFONT? {
        let name = wide("Consolas")
        let height: Int32 = -px(size)
        return name.withUnsafeBufferPointer { buf -> HFONT? in
            CreateFontW(height, 0, 0, 0, 400, 0, 0, 0,
                        DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY),
                        DWORD(FIXED_PITCH), buf.baseAddress)
        }
    }

    private func child(_ className: String, _ text: String, id: Int32,
                       x: Double, y: Double, w: Double, h: Double, style: DWORD) -> HWND? {
        let hwndChild = wide(className).withUnsafeBufferPointer { cls in
            wide(text).withUnsafeBufferPointer { txt in
                CreateWindowExW(0, cls.baseAddress, txt.baseAddress,
                                DWORD(WS_CHILD | WS_VISIBLE) | style,
                                px(x), px(y), px(w), px(h),
                                hwnd, HMENU(bitPattern: UInt(Int(id))), GetModuleHandleW(nil), nil)
            }
        }
        if let hwndChild, let font {
            SendMessageW(hwndChild, kWM_SETFONT, WPARAM(UInt(bitPattern: UnsafeRawPointer(font))), 1)
        }
        if id != 0 { controls[id] = hwndChild }
        return hwndChild
    }

    // MARK: layout (1x units, DPI-scaled by px())
    private let labelW = 110.0, rowH = 30.0, ctrlX = 128.0, ctrlW = 180.0, valX = 316.0

    private func buildControls() {
        let s = AppSettings.shared
        var y = 16.0

        // Preview row: ‹ [96x96 preview] › then the random button, centered.
        _ = child("BUTTON", "‹", id: idPrev, x: 74, y: y + 32, w: 40, h: 30, style: 0)
        previewHwnd = child(String(decoding: previewClassName.dropLast(), as: UTF16.self), "",
                            id: 0, x: 152, y: y, w: 96, h: 96, style: 0)
        _ = child("BUTTON", "›", id: idNext, x: 286, y: y + 32, w: 40, h: 30, style: 0)
        y += 104
        _ = child("BUTTON", "🎲 \(L("button.random"))", id: idRandom, x: 130, y: y, w: 140, h: 28, style: 0)
        y += 42

        func label(_ text: String, _ rowY: Double) {
            _ = child("STATIC", text, id: 0, x: 8, y: rowY + 5, w: labelW, h: 20, style: DWORD(SS_RIGHT))
        }

        // Character dropdown (droplist keeps it read-only). The label carries
        // an id so raising mode can hide the whole picker block.
        _ = child("STATIC", L("label.character"), id: idCharLabel, x: 8, y: y + 5,
                  w: labelW, h: 20, style: DWORD(SS_RIGHT))
        let combo = child("COMBOBOX", "", id: idCombo, x: ctrlX, y: y, w: ctrlW + 60, h: 400,
                          style: DWORD(CBS_DROPDOWNLIST | WS_VSCROLL))
        for info in Characters.all { sendString(combo, kCB_ADDSTRING, 0, info.name) }
        send(combo, kCB_SETCURSEL, WPARAM(Characters.index(of: s.selectedCharacter)))
        y += rowH + 4

        // Sliders (classic trackbars; comctl32 v6 styling lands with the
        // Phase 4 manifest).
        let sliders: [(Int32, ClosedRange<Double>, Double, Double)] = [
            (0, AppSettings.gapRange, Double(s.followGap), 1),
            (1, AppSettings.speedRange, Double(s.maxSpeed), 1),
            (2, AppSettings.scaleRange, Double(s.scale), 10),
            (3, AppSettings.sleepRange, Double(s.sleepDelay), 1),
        ]
        let names = [L("label.distance"), L("label.speed"), L("label.size"), L("label.sleep")]
        for (tag, range, value, factor) in sliders {
            label(names[Int(tag)], y)
            let bar = child("msctls_trackbar32", "", id: idSliderBase + tag,
                            x: ctrlX, y: y, w: ctrlW, h: 26, style: DWORD(TBS_HORZ))
            send(bar, kTBM_SETRANGEMIN, 1, LPARAM(Int(range.lowerBound * factor)))
            send(bar, kTBM_SETRANGEMAX, 1, LPARAM(Int(range.upperBound * factor)))
            send(bar, kTBM_SETPOS, 1, LPARAM(Int(value * factor)))
            _ = child("STATIC", fmt(tag, value), id: idValueBase + tag,
                      x: valX, y: y + 5, w: 60, h: 20, style: 0)
            y += rowH
        }
        y += 6

        // Toggles.
        for (id, text, on) in [(idAltColor, L("label.altcolor"), s.altColor),
                               (idShadow, L("label.shadow"), s.showShadow),
                               (idHideCapture, L("label.hidefromcapture"), s.hideFromCapture),
                               (idLaunch, L("label.launch"), LoginItem.isEnabled),
                               (idRaising, L("label.raising"), s.raisingMode),
                               (idRaisingIcon, L("label.raisingicon"), s.raisingIconEnabled)] {
            _ = child("BUTTON", text, id: id, x: ctrlX, y: y, w: 240, h: 22,
                      style: DWORD(BS_AUTOCHECKBOX))
            send(controls[id], kBM_SETCHECK, on ? 1 : 0)
            y += 28
        }
        y += 6

        // Global hotkeys — custom recorder controls: click one, then press
        // a Ctrl/Alt/Win + key chord (Esc cancels, Backspace/Delete clears).
        label(L("label.pausehotkey"), y)
        hotkeyHwnd = child(String(decoding: hotkeyClassName.dropLast(), as: UTF16.self), "",
                           id: idPauseHotkey, x: ctrlX, y: y, w: 170, h: 24, style: DWORD(WS_TABSTOP))
        y += rowH + 6
        label(L("label.raisinghotkey"), y)
        raisingHotkeyHwnd = child(String(decoding: hotkeyClassName.dropLast(), as: UTF16.self), "",
                                  id: idRaisingHotkey, x: ctrlX, y: y, w: 170, h: 24, style: DWORD(WS_TABSTOP))
        y += rowH + 6

        // Language (Windows-only, W10): auto / en / ko / ja / zh-Hans; needs a restart.
        label(L("label.language"), y)
        let lang = child("COMBOBOX", "", id: idLanguage, x: ctrlX, y: y, w: ctrlW, h: 200,
                         style: DWORD(CBS_DROPDOWNLIST))
        for item in [L("language.auto"), "English", "한국어", "日本語", "简体中文"] {
            sendString(lang, kCB_ADDSTRING, 0, item)
        }
        send(lang, kCB_SETCURSEL,
             WPARAM((["auto"] + Localization.supported).firstIndex(of: s.language) ?? 0))
        y += rowH
        _ = child("STATIC", L("language.note"), id: 0, x: ctrlX, y: y, w: 240, h: 18, style: 0)
        y += 30

        contentHeight = y
    }

    private var contentHeight = 480.0

    private func fmt(_ tag: Int32, _ v: Double) -> String {
        switch tag {
        case 2: return String(format: "%.1f×", v)
        case 3: return String(format: "%.0fs", v)
        default: return String(format: "%.0f", v)
        }
    }

    // MARK: events
    fileprivate func handleCommand(id: Int32, code: UInt32) {
        let s = AppSettings.shared
        switch id {
        case idCombo where code == kCBN_SELCHANGE:
            let i = Int(send(controls[idCombo], kCB_GETCURSEL))
            if Characters.all.indices.contains(i) { applyCharacter(Characters.all[i].folder) }
        case idPrev: stepCharacter(-1)
        case idNext: stepCharacter(1)
        case idRandom:
            if !Characters.all.isEmpty {
                applyCharacter(Characters.all[Int.random(in: 0..<Characters.all.count)].folder)
            }
        case idAltColor:
            s.altColor = send(controls[idAltColor], kBM_GETCHECK) == 1
            SettingsDialog.onCharacterChanged?()
            reloadPreview()
        case idShadow:
            s.showShadow = send(controls[idShadow], kBM_GETCHECK) == 1
        case idHideCapture:
            s.hideFromCapture = send(controls[idHideCapture], kBM_GETCHECK) == 1
            NotificationCenter.default.post(name: .captureProtectionChanged, object: nil)
        case idLaunch:
            let wantOn = send(controls[idLaunch], kBM_GETCHECK) == 1
            if !LoginItem.setEnabled(wantOn) {
                send(controls[idLaunch], kBM_SETCHECK, wantOn ? 0 : 1)   // revert on failure
            }
        case idRaising:
            s.raisingMode = send(controls[idRaising], kBM_GETCHECK) == 1
            updateModeVisibility()
            NotificationCenter.default.post(name: .raisingChanged, object: nil)   // switch follower
        case idRaisingIcon:
            s.raisingIconEnabled = send(controls[idRaisingIcon], kBM_GETCHECK) == 1
            NotificationCenter.default.post(name: .raisingIconChanged, object: nil)
        case idLanguage where code == kCBN_SELCHANGE:
            let i = Int(send(controls[idLanguage], kCB_GETCURSEL))
            let options = ["auto"] + Localization.supported
            s.language = options.indices.contains(i) ? options[i] : "auto"
        default:
            break
        }
    }

    fileprivate func handleSlider(_ bar: HWND) {
        let id = GetDlgCtrlID(bar)
        let tag = id - idSliderBase
        guard (0...3).contains(tag) else { return }
        let pos = Double(send(bar, kTBM_GETPOS))
        let s = AppSettings.shared
        let v: Double
        switch tag {
        case 0: v = pos; s.followGap = CGFloat(v)
        case 1: v = pos; s.maxSpeed = CGFloat(v)
        case 2: v = pos / 10; s.scale = CGFloat(v)   // reflected on the next render tick
        default: v = pos; s.sleepDelay = CGFloat(v)
        }
        wide(fmt(tag, v)).withUnsafeBufferPointer {
            _ = SetWindowTextW(controls[idValueBase + tag], $0.baseAddress)
        }
    }

    private func stepCharacter(_ delta: Int) {
        let all = Characters.all
        guard !all.isEmpty else { return }
        let i = Characters.index(of: AppSettings.shared.selectedCharacter)
        let n = ((i + delta) % all.count + all.count) % all.count
        applyCharacter(all[n].folder)
    }

    // Single place that switches character: persist, sync the dropdown, reload
    // the live follower, and refresh the preview (macOS applyCharacter mirror).
    private func applyCharacter(_ folder: String) {
        AppSettings.shared.selectedCharacter = folder
        send(controls[idCombo], kCB_SETCURSEL, WPARAM(Characters.index(of: folder)))
        SettingsDialog.onCharacterChanged?()
        reloadPreview()
    }

    // MARK: preview (idle-down frames, nearest-scaled into a 96x96 box)
    private func reloadPreview() {
        let folder = AppSettings.shared.selectedCharacter
        let subdir = Characters.spriteSubdir(folder)
        let xml = Sprite.loadText("AnimData", ext: "xml", subdir: subdir)
        var cells = Sprite.slicedSheetBuffers("Idle-Anim", anim: "Idle", subdir: subdir, xml: xml)
        if cells.isEmpty { cells = Sprite.slicedSheetBuffers("Walk-Anim", anim: "Walk", subdir: subdir, xml: xml) }
        previewFrames = cells.first ?? []   // row 0 = facing down (PMD order)
        previewIndex = 0
        if let previewHwnd { InvalidateRect(previewHwnd, nil, true) }
    }

    fileprivate func tickPreview() {
        guard previewFrames.count > 1 else { return }
        previewIndex = (previewIndex + 1) % previewFrames.count
        if let previewHwnd { InvalidateRect(previewHwnd, nil, false) }
    }

    // MARK: global-hotkey recorders (pause + raising window)

    fileprivate func hotkeyDisplayText(for id: Int32) -> String {
        if hotkeyRecordingId == id { return L("hotkey.recording") }
        let s = AppSettings.shared
        if id == idRaisingHotkey {
            return s.raisingHotkeyKeyCode < 0 ? L("hotkey.none") : s.raisingHotkeyLabel
        }
        return s.pauseHotkeyKeyCode < 0 ? L("hotkey.none") : s.pauseHotkeyLabel
    }

    fileprivate func startHotkeyRecording(_ id: Int32) {
        hotkeyRecordingId = id
        repaintHotkeys()
    }

    fileprivate func cancelHotkeyRecording(_ id: Int32) {
        if hotkeyRecordingId == id { hotkeyRecordingId = 0; repaintHotkeys() }
    }

    fileprivate func hotkeyKeyDown(_ vk: Int) {
        let id = hotkeyRecordingId
        guard id != 0 else { return }
        // Ignore modifier-only keys — wait for the real key of the chord.
        let modOnly: Set<Int> = [0x10, 0x11, 0x12, 0x5B, 0x5C, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5]
        if modOnly.contains(vk) { return }
        if vk == 0x1B { hotkeyRecordingId = 0; repaintHotkeys(); return }    // Esc cancels
        if vk == 0x08 || vk == 0x2E {                                        // Backspace/Delete clears
            setHotkeyBinding(code: -1, mods: 0, label: L("hotkey.none"), for: id)
            finishHotkey(id); return
        }
        let ctrl = pressed(0x11), alt = pressed(0x12), shift = pressed(0x10)
        let win = pressed(0x5B) || pressed(0x5C)
        guard ctrl || alt || win else { MessageBeep(0xFFFFFFFF); return }     // require a modifier
        var mods = 0
        if alt { mods |= kMOD_ALT }
        if ctrl { mods |= kMOD_CONTROL }
        if shift { mods |= kMOD_SHIFT }
        if win { mods |= kMOD_WIN }
        setHotkeyBinding(code: vk, mods: mods,
                         label: hotkeyLabel(ctrl: ctrl, alt: alt, shift: shift, win: win, vk: vk),
                         for: id)
        finishHotkey(id)
    }

    private func setHotkeyBinding(code: Int, mods: Int, label: String, for id: Int32) {
        let s = AppSettings.shared
        if id == idRaisingHotkey {
            s.raisingHotkeyKeyCode = code
            s.raisingHotkeyModifiers = mods
            s.raisingHotkeyLabel = label
        } else {
            s.pauseHotkeyKeyCode = code
            s.pauseHotkeyModifiers = mods
            s.pauseHotkeyLabel = label
        }
    }

    private func pressed(_ vk: Int) -> Bool { (Int(GetKeyState(Int32(vk))) & 0x8000) != 0 }

    private func finishHotkey(_ id: Int32) {
        hotkeyRecordingId = 0
        NotificationCenter.default.post(
            name: id == idRaisingHotkey ? .raisingHotkeyChanged : .pauseHotkeyChanged, object: nil)
        repaintHotkeys()
    }

    private func repaintHotkeys() {
        InvalidateRect(hotkeyHwnd, nil, true)
        InvalidateRect(raisingHotkeyHwnd, nil, true)
    }

    private func hotkeyLabel(ctrl: Bool, alt: Bool, shift: Bool, win: Bool, vk: Int) -> String {
        var parts: [String] = []
        if ctrl { parts.append("Ctrl") }
        if alt { parts.append("Alt") }
        if shift { parts.append("Shift") }
        if win { parts.append("Win") }
        parts.append(hotkeyKeyName(vk))
        return parts.joined(separator: "+")
    }

    private func hotkeyKeyName(_ vk: Int) -> String {
        switch vk {
        case 0x41...0x5A: return String(UnicodeScalar(UInt8(vk)))   // A–Z
        case 0x30...0x39: return String(vk - 0x30)                  // 0–9
        case 0x70...0x7B: return "F\(vk - 0x6F)"                    // F1–F12
        case 0x20: return "Space"
        case 0x0D: return "Enter"
        case 0x25: return "Left"
        case 0x26: return "Up"
        case 0x27: return "Right"
        case 0x28: return "Down"
        default: return "Key\(vk)"
        }
    }

    fileprivate func paintHotkey(_ hwnd: HWND?) {
        var ps = PAINTSTRUCT()
        guard let hdc = BeginPaint(hwnd, &ps) else { return }
        defer { EndPaint(hwnd, &ps) }
        var rc = RECT()
        GetClientRect(hwnd, &rc)
        FillRect(hdc, &rc, GetSysColorBrush(kCOLOR_WINDOW))
        let focused = GetFocus() == hwnd
        if let border = GetSysColorBrush(focused ? kCOLOR_HIGHLIGHT : kCOLOR_GRAYTEXT) {
            FrameRect(hdc, &rc, border)
        }
        SetBkMode(hdc, TRANSPARENT)
        SetTextColor(hdc, GetSysColor(kCOLOR_WINDOWTEXT))
        if let font { SelectObject(hdc, font) }
        let text = wide(hotkeyDisplayText(for: GetDlgCtrlID(hwnd)))
        _ = text.withUnsafeBufferPointer {
            DrawTextW(hdc, $0.baseAddress, -1, &rc, kDT_CENTERED)
        }
    }

    fileprivate func paintPreview(_ hwnd: HWND?) {
        var ps = PAINTSTRUCT()
        guard let hdc = BeginPaint(hwnd, &ps) else { return }
        defer { EndPaint(hwnd, &ps) }
        var rc = RECT()
        GetClientRect(hwnd, &rc)
        let w = Int(rc.right - rc.left), h = Int(rc.bottom - rc.top)
        guard w > 0, h > 0 else { return }

        // Compose on the window background color into a DIB, then blit.
        var bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        bmi.bmiHeader.biWidth = Int32(w)
        bmi.bmiHeader.biHeight = -Int32(h)
        bmi.bmiHeader.biPlanes = 1
        bmi.bmiHeader.biBitCount = 32
        bmi.bmiHeader.biCompression = DWORD(BI_RGB)
        let mem = CreateCompatibleDC(hdc)
        var bitsRaw: UnsafeMutableRawPointer? = nil
        guard let dib = CreateDIBSection(hdc, &bmi, UINT(DIB_RGB_COLORS), &bitsRaw, nil, 0),
              let bitsRaw else { if mem != nil { DeleteDC(mem) }; return }
        defer { DeleteObject(dib); DeleteDC(mem) }
        SelectObject(mem, dib)

        let bg = GetSysColor(COLOR_WINDOW)
        let bgB = UInt8((bg >> 16) & 0xFF), bgG = UInt8((bg >> 8) & 0xFF), bgR = UInt8(bg & 0xFF)
        let dst = bitsRaw.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(w * h) {
            dst[i * 4] = bgB; dst[i * 4 + 1] = bgG; dst[i * 4 + 2] = bgR; dst[i * 4 + 3] = 255
        }

        if previewFrames.indices.contains(previewIndex) {
            let frame = previewFrames[previewIndex]
            let fw = frame.width, fh = frame.height
            if fw > 0, fh > 0 {
                let factor = min(Double(w) / Double(fw), Double(h) / Double(fh))
                let dw = Int(Double(fw) * factor), dh = Int(Double(fh) * factor)
                let ox = (w - dw) / 2, oy = (h - dh) / 2
                let src = frame.pixels
                let inv = 1.0 / factor
                for y in 0..<dh {
                    let sy = min(fh - 1, Int(Double(y) * inv))
                    for x in 0..<dw {
                        let sx = min(fw - 1, Int(Double(x) * inv))
                        let s = (sy * fw + sx) * 4
                        let a = UInt32(src[s + 3])
                        guard a > 0 else { continue }
                        let d = ((oy + y) * w + (ox + x)) * 4
                        let ia = 255 - a
                        // src is premultiplied RGBA; bg is opaque.
                        dst[d]     = UInt8((UInt32(src[s + 2]) * 255 + UInt32(dst[d]) * ia) / 255)
                        dst[d + 1] = UInt8((UInt32(src[s + 1]) * 255 + UInt32(dst[d + 1]) * ia) / 255)
                        dst[d + 2] = UInt8((UInt32(src[s]) * 255 + UInt32(dst[d + 2]) * ia) / 255)
                    }
                }
            }
        }
        BitBlt(hdc, 0, 0, Int32(w), Int32(h), mem, 0, 0, SRCCOPY)
    }
}
