//go:build windows

/**
 * Windows 电脑控制驱动：基于纯 Go Win32 API（SendInput / EnumWindows / AttachThreadInput / GDI）实现。
 */
package control

import (
	"bytes"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"unicode/utf16"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	user32   = windows.NewLazySystemDLL("user32.dll")
	gdi32    = windows.NewLazySystemDLL("gdi32.dll")
	dwmapi   = windows.NewLazySystemDLL("dwmapi.dll")
	kernel32 = windows.NewLazySystemDLL("kernel32.dll")

	pSetDpiCtx        = user32.NewProc("SetProcessDpiAwarenessContext")
	pSendInput        = user32.NewProc("SendInput")
	pGetCursorPos     = user32.NewProc("GetCursorPos")
	pGetSystemMetrics = user32.NewProc("GetSystemMetrics")
	pEnumMonitors     = user32.NewProc("EnumDisplayMonitors")
	pGetMonitorInfoW  = user32.NewProc("GetMonitorInfoW")
	pEnumWindows      = user32.NewProc("EnumWindows")
	pIsWindowVisible  = user32.NewProc("IsWindowVisible")
	pIsIconic         = user32.NewProc("IsIconic")
	pGetWindowTextW   = user32.NewProc("GetWindowTextW")
	pGetWindowLenW    = user32.NewProc("GetWindowTextLengthW")
	pGetWindowLongW   = user32.NewProc("GetWindowLongW")
	pGetWindowRect    = user32.NewProc("GetWindowRect")
	pGetForeground    = user32.NewProc("GetForegroundWindow")
	pGetWinThreadPID  = user32.NewProc("GetWindowThreadProcessId")
	pShowWindow       = user32.NewProc("ShowWindow")
	pSetForeground    = user32.NewProc("SetForegroundWindow")
	pBringToTop       = user32.NewProc("BringWindowToTop")
	pAttachThreadIn   = user32.NewProc("AttachThreadInput")
	pGetDpiForMonitor = windows.NewLazySystemDLL("shcore.dll").NewProc("GetDpiForMonitor")
	pOpenInputDesktop = user32.NewProc("OpenInputDesktop")
	pCloseDesktop     = user32.NewProc("CloseDesktop")
	pOpenClipboard    = user32.NewProc("OpenClipboard")
	pEmptyClipboard   = user32.NewProc("EmptyClipboard")
	pSetClipboardData = user32.NewProc("SetClipboardData")
	pCloseClipboard   = user32.NewProc("CloseClipboard")
	pGetDC            = user32.NewProc("GetDC")
	pReleaseDC        = user32.NewProc("ReleaseDC")

	pDwmGetAttr = dwmapi.NewProc("DwmGetWindowAttribute")

	pGetCurThreadID = kernel32.NewProc("GetCurrentThreadId")
	pGlobalAlloc    = kernel32.NewProc("GlobalAlloc")
	pGlobalLock     = kernel32.NewProc("GlobalLock")
	pGlobalUnlock   = kernel32.NewProc("GlobalUnlock")
	pRtlMoveMemory  = kernel32.NewProc("RtlMoveMemory")

	pCreateCompatDC  = gdi32.NewProc("CreateCompatibleDC")
	pCreateCompatBmp = gdi32.NewProc("CreateCompatibleBitmap")
	pSelectObject    = gdi32.NewProc("SelectObject")
	pBitBlt          = gdi32.NewProc("BitBlt")
	pGetDIBits       = gdi32.NewProc("GetDIBits")
	pDeleteObject    = gdi32.NewProc("DeleteObject")
	pDeleteDC        = gdi32.NewProc("DeleteDC")
)

const (
	inputMouse    = 0
	inputKeyboard = 1

	mouseMove        = 0x0001
	mouseLeftDown    = 0x0002
	mouseLeftUp      = 0x0004
	mouseRightDown   = 0x0008
	mouseRightUp     = 0x0010
	mouseMiddleDown  = 0x0020
	mouseMiddleUp    = 0x0040
	mouseWheel       = 0x0800
	mouseHWheel      = 0x01000
	mouseVirtualDesk = 0x4000
	mouseAbsolute    = 0x8000

	keyExtended = 0x0001
	keyUp       = 0x0002
	keyUnicode  = 0x0004

	smXVirtualScreen  = 76
	smYVirtualScreen  = 77
	smCXVirtualScreen = 78
	smCYVirtualScreen = 79

	gwlExStyle     = ^uintptr(19) // -20: GWL_EXSTYLE
	wsExToolWindow = 0x00000080
	dwmCloaked     = 14
	swRestore      = 9
	cfHDrop        = 15
	cfUnicodeText  = 13
	gmemMoveable   = 0x0002
	srccopy        = 0x00CC0020
	captureBlt     = 0x40000000
	dpiContextPMV2 = ^uintptr(3) // -4: DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
)

type winPoint struct{ x, y int32 }
type winRect struct{ left, top, right, bottom int32 }

type monitorInfoEx struct {
	cbSize    uint32
	rcMonitor winRect
	rcWork    winRect
	dwFlags   uint32
	szDevice  [32]uint16
}

type mouseInput struct {
	dx          int32
	dy          int32
	mouseData   uint32
	dwFlags     uint32
	time        uint32
	dwExtraInfo uintptr
}

type keybdInput struct {
	wVk         uint16
	wScan       uint16
	dwFlags     uint32
	time        uint32
	dwExtraInfo uintptr
}

type dropFiles struct {
	pFiles uint32
	pt     winPoint
	fNC    int32
	fWide  int32
}

type winMouseInput struct {
	typ uint32
	mi  mouseInput
}

type winKeybdInput struct {
	typ uint32
	ki  keybdInput
	pad [8]byte
}

type bitmapInfoHeader struct {
	biSize          uint32
	biWidth         int32
	biHeight        int32
	biPlanes        uint16
	biBitCount      uint16
	biCompression   uint32
	biSizeImage     uint32
	biXPelsPerMeter int32
	biYPelsPerMeter int32
	biClrUsed       uint32
	biClrImportant  uint32
}

var dpiOnce sync.Once

func ensureDPI() {
	dpiOnce.Do(func() {
		if pSetDpiCtx.Find() == nil {
			_, _, _ = pSetDpiCtx.Call(dpiContextPMV2)
		}
	})
}

type winDriver struct{}

func newDriver() Driver {
	ensureDPI()
	return winDriver{}
}

func (winDriver) Capabilities() Capabilities {
	ensureDPI()
	locked := isWorkstationLocked()
	fg, _, _ := pGetForeground.Call()
	uipi := fg != 0 && isHigherIntegrityWindow(windows.HWND(fg))
	return Capabilities{
		Platform:             "windows",
		Supported:            true,
		Mouse:                !locked,
		Keyboard:             !locked,
		Window:               !locked,
		Screen:               !locked,
		AccessibilityGranted: true,
		ScreenGranted:        true,
		ScreenLocked:         locked,
		UIPIBlocked:          uipi,
	}
}

func isWorkstationLocked() bool {
	h, _, _ := pOpenInputDesktop.Call(0, 0, 0x0100) // DESKTOP_SWITCHDESKTOP
	if h == 0 {
		return true
	}
	_, _, _ = pCloseDesktop.Call(h)
	return false
}

func currentProcessIntegrity() uint32 {
	var tok windows.Token
	if err := windows.OpenProcessToken(windows.CurrentProcess(), windows.TOKEN_QUERY, &tok); err != nil {
		return 0x2000
	}
	defer tok.Close()
	return tokenIntegrityRID(tok)
}

func tokenIntegrityRID(tok windows.Token) uint32 {
	var need uint32
	_ = windows.GetTokenInformation(tok, windows.TokenIntegrityLevel, nil, 0, &need)
	if need == 0 {
		return 0x2000
	}
	buf := make([]byte, need)
	if err := windows.GetTokenInformation(tok, windows.TokenIntegrityLevel, &buf[0], need, &need); err != nil {
		return 0x2000
	}
	tml := (*windows.Tokenmandatorylabel)(unsafe.Pointer(&buf[0]))
	if tml.Label.Sid == nil {
		return 0x2000
	}
	cnt := tml.Label.Sid.SubAuthorityCount()
	if cnt == 0 {
		return 0x2000
	}
	return tml.Label.Sid.SubAuthority(uint32(cnt - 1))
}

func isHigherIntegrityWindow(hwnd windows.HWND) bool {
	var pid uint32
	_, _, _ = pGetWinThreadPID.Call(uintptr(hwnd), uintptr(unsafe.Pointer(&pid)))
	if pid == 0 {
		return false
	}
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return true // 无法以受限查询打开通常意味着高权限或系统保护进程
	}
	defer windows.CloseHandle(h)
	var tok windows.Token
	if err := windows.OpenProcessToken(h, windows.TOKEN_QUERY, &tok); err != nil {
		return true
	}
	defer tok.Close()
	return tokenIntegrityRID(tok) > currentProcessIntegrity()
}

var (
	enumCBOnce sync.Once
	enumDispCB uintptr
	enumWinCB  uintptr
	enumMu     sync.Mutex
	enumSeq    uintptr
	enumDisps  = map[uintptr]*[]Display{}
	enumWins   = map[uintptr]*enumWindowState{}
)

type enumWindowState struct {
	fg      uintptr
	selfPID uint32
	list    []WindowInfo
}

/** initEnumCallbacks：全局只注册一次枚举回调，避免反复调用 syscall.NewCallback 耗尽运行时名额 */
func initEnumCallbacks() {
	enumCBOnce.Do(func() {
		enumDispCB = syscall.NewCallback(enumMonitorProc)
		enumWinCB = syscall.NewCallback(enumWindowProc)
	})
}

func registerEnumID() uintptr {
	enumSeq++
	if enumSeq == 0 {
		enumSeq++
	}
	return enumSeq
}

func enumMonitorProc(hMon uintptr, _ uintptr, _ *winRect, lParam uintptr) uintptr {
	var mi monitorInfoEx
	mi.cbSize = uint32(unsafe.Sizeof(mi))
	r, _, _ := pGetMonitorInfoW.Call(hMon, uintptr(unsafe.Pointer(&mi)))
	if r == 0 {
		return 1
	}
	scale := 1.0
	if pGetDpiForMonitor.Find() == nil {
		var dx, dy uint32
		hr, _, _ := pGetDpiForMonitor.Call(hMon, 0, uintptr(unsafe.Pointer(&dx)), uintptr(unsafe.Pointer(&dy)))
		if hr == 0 && dx > 0 {
			scale = float64(dx) / 96.0
		}
	}
	primary := (mi.dwFlags & 1) != 0
	name := windows.UTF16ToString(mi.szDevice[:])
	if primary {
		name = "主显示器"
	}
	d := Display{
		ID:      strconv.FormatUint(uint64(hMon), 10),
		Name:    name,
		X:       int(mi.rcMonitor.left),
		Y:       int(mi.rcMonitor.top),
		Width:   int(mi.rcMonitor.right - mi.rcMonitor.left),
		Height:  int(mi.rcMonitor.bottom - mi.rcMonitor.top),
		Scale:   scale,
		Primary: primary,
	}
	enumMu.Lock()
	if list := enumDisps[lParam]; list != nil {
		*list = append(*list, d)
	}
	enumMu.Unlock()
	return 1
}

func (winDriver) Displays() ([]Display, error) {
	ensureDPI()
	initEnumCallbacks()
	var list []Display
	enumMu.Lock()
	id := registerEnumID()
	enumDisps[id] = &list
	enumMu.Unlock()
	defer func() {
		enumMu.Lock()
		delete(enumDisps, id)
		enumMu.Unlock()
	}()
	_, _, _ = pEnumMonitors.Call(0, 0, enumDispCB, id)
	return list, nil
}

func (winDriver) CursorPos() (int, int, error) {
	var pt winPoint
	r, _, err := pGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	if r == 0 {
		return 0, 0, err
	}
	return int(pt.x), int(pt.y), nil
}

func sysMetric(n int) int {
	r, _, _ := pGetSystemMetrics.Call(uintptr(n))
	return int(int32(r))
}

func sendMouseInput(mi mouseInput) error {
	in := winMouseInput{typ: inputMouse, mi: mi}
	r, _, err := pSendInput.Call(1, uintptr(unsafe.Pointer(&in)), unsafe.Sizeof(in))
	if r == 0 {
		return err
	}
	return nil
}

func sendKeybdInput(ki keybdInput) error {
	in := winKeybdInput{typ: inputKeyboard, ki: ki}
	r, _, err := pSendInput.Call(1, uintptr(unsafe.Pointer(&in)), unsafe.Sizeof(in))
	if r == 0 {
		return err
	}
	return nil
}

func (winDriver) MoveMouse(x, y int) error {
	ensureDPI()
	vx := sysMetric(smXVirtualScreen)
	vy := sysMetric(smYVirtualScreen)
	vw := max(1, sysMetric(smCXVirtualScreen))
	vh := max(1, sysMetric(smCYVirtualScreen))
	nx := int32((int64(x-vx)*65535 + int64(vw-1)/2) / int64(max(1, vw-1)))
	ny := int32((int64(y-vy)*65535 + int64(vh-1)/2) / int64(max(1, vh-1)))
	return sendMouseInput(mouseInput{
		dx:      nx,
		dy:      ny,
		dwFlags: mouseMove | mouseAbsolute | mouseVirtualDesk,
	})
}

func (winDriver) MouseButton(button string, down bool) error {
	var fl uint32
	switch strings.ToLower(button) {
	case "right":
		if down {
			fl = mouseRightDown
		} else {
			fl = mouseRightUp
		}
	case "middle":
		if down {
			fl = mouseMiddleDown
		} else {
			fl = mouseMiddleUp
		}
	default:
		if down {
			fl = mouseLeftDown
		} else {
			fl = mouseLeftUp
		}
	}
	return sendMouseInput(mouseInput{dwFlags: fl})
}

func (winDriver) Scroll(dx, dy int) error {
	if dy != 0 {
		if err := sendMouseInput(mouseInput{mouseData: uint32(int32(dy * 3)), dwFlags: mouseWheel}); err != nil {
			return err
		}
	}
	if dx != 0 {
		return sendMouseInput(mouseInput{mouseData: uint32(int32(dx * 3)), dwFlags: mouseHWheel})
	}
	return nil
}

func (winDriver) KeyEvent(key string, down bool, _ []string) error {
	vk, ext, ok := winKeyCode(key)
	if !ok {
		return fmt.Errorf("不支持的按键：%s", key)
	}
	var fl uint32
	if !down {
		fl |= keyUp
	}
	if ext {
		fl |= keyExtended
	}
	return sendKeybdInput(keybdInput{wVk: vk, dwFlags: fl})
}

func (winDriver) ClearModifiers() error {
	for _, vk := range []uint16{0x10, 0x11, 0x12, 0x5B} {
		_ = sendKeybdInput(keybdInput{wVk: vk, dwFlags: keyUp})
	}
	return nil
}

func (winDriver) TypeUnicode(text string) error {
	for _, code := range utf16.Encode([]rune(text)) {
		if err := sendKeybdInput(keybdInput{wScan: code, dwFlags: keyUnicode}); err != nil {
			return err
		}
		if err := sendKeybdInput(keybdInput{wScan: code, dwFlags: keyUnicode | keyUp}); err != nil {
			return err
		}
	}
	return nil
}

func (d winDriver) PasteText(text string) error {
	u16 := utf16.Encode([]rune(text + "\x00"))
	bytesLen := uintptr(len(u16) * 2)
	hMem, _, err := pGlobalAlloc.Call(gmemMoveable, bytesLen)
	if hMem == 0 {
		return err
	}
	ptr, _, err := pGlobalLock.Call(hMem)
	if ptr == 0 {
		return err
	}
	_, _, _ = pRtlMoveMemory.Call(ptr, uintptr(unsafe.Pointer(&u16[0])), bytesLen)
	_, _, _ = pGlobalUnlock.Call(hMem)

	ok, _, err := pOpenClipboard.Call(0)
	if ok == 0 {
		return err
	}
	_, _, _ = pEmptyClipboard.Call()
	_, _, _ = pSetClipboardData.Call(cfUnicodeText, hMem)
	_, _, _ = pCloseClipboard.Call()

	_ = d.KeyEvent("ctrl", true, nil)
	_ = d.KeyEvent("v", true, nil)
	_ = d.KeyEvent("v", false, nil)
	_ = d.KeyEvent("ctrl", false, nil)
	return nil
}

func (winDriver) SetClipboardFiles(paths []string) error {
	var packed []uint16
	for _, item := range paths {
		abs, err := filepath.Abs(item)
		if err != nil {
			return err
		}
		packed = append(packed, utf16.Encode([]rune(abs))...)
		packed = append(packed, 0)
	}
	if len(packed) == 0 {
		return nil
	}
	packed = append(packed, 0)
	header := dropFiles{pFiles: uint32(unsafe.Sizeof(dropFiles{})), fWide: 1}
	headerSize := int(unsafe.Sizeof(header))
	total := headerSize + len(packed)*2
	hMem, _, err := pGlobalAlloc.Call(gmemMoveable, uintptr(total))
	if hMem == 0 {
		return err
	}
	ptr, _, err := pGlobalLock.Call(hMem)
	if ptr == 0 {
		return err
	}
	mem := unsafe.Slice((*byte)(unsafe.Pointer(ptr)), total)
	copy(mem, unsafe.Slice((*byte)(unsafe.Pointer(&header)), headerSize))
	copy(mem[headerSize:], unsafe.Slice((*byte)(unsafe.Pointer(&packed[0])), len(packed)*2))
	_, _, _ = pGlobalUnlock.Call(hMem)
	ok, _, err := pOpenClipboard.Call(0)
	if ok == 0 {
		return err
	}
	_, _, _ = pEmptyClipboard.Call()
	set, _, err := pSetClipboardData.Call(cfHDrop, hMem)
	_, _, _ = pCloseClipboard.Call()
	if set == 0 {
		return err
	}
	return nil
}

func enumWindowProc(hwnd uintptr, lParam uintptr) uintptr {
	enumMu.Lock()
	st := enumWins[lParam]
	var fg uintptr
	var selfPID uint32
	if st != nil {
		fg = st.fg
		selfPID = st.selfPID
	}
	enumMu.Unlock()
	if st == nil {
		return 0
	}
	vis, _, _ := pIsWindowVisible.Call(hwnd)
	if vis == 0 {
		return 1
	}
	exStyle, _, _ := pGetWindowLongW.Call(hwnd, gwlExStyle)
	if (uint32(exStyle) & wsExToolWindow) != 0 {
		return 1
	}
	var cloaked uint32
	if pDwmGetAttr.Find() == nil {
		_, _, _ = pDwmGetAttr.Call(hwnd, dwmCloaked, uintptr(unsafe.Pointer(&cloaked)), unsafe.Sizeof(cloaked))
		if cloaked != 0 {
			return 1
		}
	}
	tLen, _, _ := pGetWindowLenW.Call(hwnd)
	if tLen == 0 {
		return 1
	}
	buf := make([]uint16, tLen+1)
	_, _, _ = pGetWindowTextW.Call(hwnd, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	title := strings.TrimSpace(windows.UTF16ToString(buf))
	if title == "" {
		return 1
	}
	var pid uint32
	_, _, _ = pGetWinThreadPID.Call(hwnd, uintptr(unsafe.Pointer(&pid)))
	if pid == selfPID {
		return 1
	}
	var rc winRect
	_, _, _ = pGetWindowRect.Call(hwnd, uintptr(unsafe.Pointer(&rc)))
	if rc.right-rc.left < 60 || rc.bottom-rc.top < 40 {
		return 1
	}
	iconic, _, _ := pIsIconic.Call(hwnd)
	appName := processName(pid)
	info := WindowInfo{
		ID:          strconv.FormatUint(uint64(hwnd), 10),
		PID:         int(pid),
		App:         appName,
		Title:       title,
		X:           int(rc.left),
		Y:           int(rc.top),
		Width:       int(rc.right - rc.left),
		Height:      int(rc.bottom - rc.top),
		Active:      hwnd == fg,
		Minimized:   iconic != 0,
		UIPIBlocked: isHigherIntegrityWindow(windows.HWND(hwnd)),
	}
	enumMu.Lock()
	if enumWins[lParam] == st {
		st.list = append(st.list, info)
	}
	enumMu.Unlock()
	return 1
}

func (winDriver) Windows() ([]WindowInfo, error) {
	ensureDPI()
	initEnumCallbacks()
	fg, _, _ := pGetForeground.Call()
	st := &enumWindowState{fg: fg, selfPID: windows.GetCurrentProcessId()}
	enumMu.Lock()
	id := registerEnumID()
	enumWins[id] = st
	enumMu.Unlock()
	defer func() {
		enumMu.Lock()
		delete(enumWins, id)
		enumMu.Unlock()
	}()
	_, _, _ = pEnumWindows.Call(enumWinCB, id)
	return st.list, nil
}

func processName(pid uint32) string {
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return ""
	}
	defer windows.CloseHandle(h)
	buf := make([]uint16, windows.MAX_PATH)
	n := uint32(len(buf))
	if err := windows.QueryFullProcessImageName(h, 0, &buf[0], &n); err != nil {
		return ""
	}
	return filepath.Base(windows.UTF16ToString(buf[:n]))
}

func (winDriver) FocusWindow(id string) error {
	hVal, err := strconv.ParseUint(id, 10, 64)
	if err != nil || hVal == 0 {
		return fmt.Errorf("无效窗口编号：%s", id)
	}
	hwnd := uintptr(hVal)
	if isHigherIntegrityWindow(windows.HWND(hwnd)) {
		return ErrUIPIBlocked
	}
	iconic, _, _ := pIsIconic.Call(hwnd)
	if iconic != 0 {
		_, _, _ = pShowWindow.Call(hwnd, swRestore)
	}
	fg, _, _ := pGetForeground.Call()
	curTid, _, _ := pGetCurThreadID.Call()
	var fgTid uintptr
	if fg != 0 {
		fgTid, _, _ = pGetWinThreadPID.Call(fg, 0)
	}
	attached := false
	if fgTid != 0 && fgTid != curTid {
		r, _, _ := pAttachThreadIn.Call(curTid, fgTid, 1)
		attached = r != 0
	}
	ok, _, _ := pSetForeground.Call(hwnd)
	_, _, _ = pBringToTop.Call(hwnd)
	if attached {
		_, _, _ = pAttachThreadIn.Call(curTid, fgTid, 0)
	}
	if ok == 0 {
		return fmt.Errorf("无法切到目标窗口")
	}
	return nil
}

func (d winDriver) CaptureDisplay(displayID string, maxEdge int, quality int) (*ScreenFrame, error) {
	ensureDPI()
	displays, err := d.Displays()
	if err != nil || len(displays) == 0 {
		return nil, ErrUnsupported
	}
	target := displays[0]
	for _, disp := range displays {
		if (displayID != "" && disp.ID == displayID) || (displayID == "" && disp.Primary) {
			target = disp
			break
		}
	}
	if target.Width <= 0 || target.Height <= 0 {
		return nil, ErrUnsupported
	}
	screenDC, _, _ := pGetDC.Call(0)
	if screenDC == 0 {
		return nil, fmt.Errorf("获取屏幕设备上下文失败")
	}
	defer pReleaseDC.Call(0, screenDC)
	memDC, _, _ := pCreateCompatDC.Call(screenDC)
	if memDC == 0 {
		return nil, fmt.Errorf("创建兼容绘制上下文失败")
	}
	defer pDeleteDC.Call(memDC)
	bmp, _, _ := pCreateCompatBmp.Call(screenDC, uintptr(target.Width), uintptr(target.Height))
	if bmp == 0 {
		return nil, fmt.Errorf("创建位图失败")
	}
	defer pDeleteObject.Call(bmp)
	old, _, _ := pSelectObject.Call(memDC, bmp)
	defer pSelectObject.Call(memDC, old)

	ok, _, _ := pBitBlt.Call(memDC, 0, 0, uintptr(target.Width), uintptr(target.Height), screenDC, uintptr(target.X), uintptr(target.Y), srccopy|captureBlt)
	if ok == 0 {
		return nil, fmt.Errorf("屏幕抓取失败")
	}
	hdr := bitmapInfoHeader{
		biSize:        uint32(unsafe.Sizeof(bitmapInfoHeader{})),
		biWidth:       int32(target.Width),
		biHeight:      -int32(target.Height), // 自顶向下扫描
		biPlanes:      1,
		biBitCount:    32,
		biCompression: 0, // BI_RGB
	}
	pix := make([]byte, target.Width*target.Height*4)
	r, _, _ := pGetDIBits.Call(memDC, bmp, 0, uintptr(target.Height), uintptr(unsafe.Pointer(&pix[0])), uintptr(unsafe.Pointer(&hdr)), 0)
	if r == 0 {
		return nil, fmt.Errorf("读取屏幕像素失败")
	}
	edge := maxEdge
	if edge <= 0 {
		edge = 1280
	}
	dstW, dstH := target.Width, target.Height
	if m := max(dstW, dstH); m > edge {
		dstW = max(1, dstW*edge/m)
		dstH = max(1, dstH*edge/m)
	}
	img := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for y := range dstH {
		sy := y * target.Height / dstH
		rowOff := sy * target.Width * 4
		for x := range dstW {
			sx := x * target.Width / dstW
			p := rowOff + sx*4
			img.SetRGBA(x, y, color.RGBA{R: pix[p+2], G: pix[p+1], B: pix[p], A: 255})
		}
	}
	q := quality
	if q < 20 || q > 95 {
		q = 68
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: q}); err != nil {
		return nil, err
	}
	return &ScreenFrame{
		DisplayID:   target.ID,
		Width:       target.Width,
		Height:      target.Height,
		ImageWidth:  dstW,
		ImageHeight: dstH,
		Format:      "jpeg",
		Data:        buf.Bytes(),
	}, nil
}

func (winDriver) RequestPermissions(string) error { return nil }

func winKeyCode(k string) (uint16, bool, bool) {
	k = normKey(k)
	if len(k) == 1 && k[0] >= 'a' && k[0] <= 'z' {
		return uint16('A' + (k[0] - 'a')), false, true
	}
	if len(k) == 1 && k[0] >= '0' && k[0] <= '9' {
		return uint16(k[0]), false, true
	}
	table := map[string]struct {
		vk  uint16
		ext bool
	}{
		"-": {0xBD, false}, "=": {0xBB, false}, "[": {0xDB, false}, "]": {0xDD, false},
		"\\": {0xDC, false}, ";": {0xBA, false}, "'": {0xDE, false}, ",": {0xBC, false},
		".": {0xBE, false}, "/": {0xBF, false}, "`": {0xC0, false},
		"enter": {0x0D, false}, "tab": {0x09, false}, "space": {0x20, false},
		"backspace": {0x08, false}, "esc": {0x1B, false},
		"delete": {0x2E, true}, "home": {0x24, true}, "end": {0x23, true},
		"pageup": {0x21, true}, "pagedown": {0x22, true},
		"left": {0x25, true}, "up": {0x26, true}, "right": {0x27, true}, "down": {0x28, true},
		"f1": {0x70, false}, "f2": {0x71, false}, "f3": {0x72, false}, "f4": {0x73, false},
		"f5": {0x74, false}, "f6": {0x75, false}, "f7": {0x76, false}, "f8": {0x77, false},
		"f9": {0x78, false}, "f10": {0x79, false}, "f11": {0x7A, false}, "f12": {0x7B, false},
		"shift": {0x10, false}, "ctrl": {0x11, false}, "alt": {0x12, false}, "cmd": {0x5B, true},
	}
	v, ok := table[k]
	return v.vk, v.ext, ok
}
