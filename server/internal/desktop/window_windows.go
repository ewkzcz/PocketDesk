//go:build windows

package desktop

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"unsafe"

	"github.com/jchv/go-webview2"
)

var (
	user32                         = syscall.NewLazyDLL("user32.dll")
	procGetMonitorInfoW            = user32.NewProc("GetMonitorInfoW")
	procMonitorFromWin             = user32.NewProc("MonitorFromWindow")
	procSetWindowPos               = user32.NewProc("SetWindowPos")
	procGetWindowRect              = user32.NewProc("GetWindowRect")
	procIsZoomed                   = user32.NewProc("IsZoomed")
	procShowWindow                 = user32.NewProc("ShowWindow")
	procReleaseCapture             = user32.NewProc("ReleaseCapture")
	procSendMessageW               = user32.NewProc("SendMessageW")
	procGetWindowLongW             = user32.NewProc("GetWindowLongW")
	procSetWindowLongW             = user32.NewProc("SetWindowLongW")
	procSetLayeredWindowAttributes = user32.NewProc("SetLayeredWindowAttributes")
	procSetDpiCtx                  = user32.NewProc("SetProcessDpiAwarenessContext")
	procGetDpiForWindow            = user32.NewProc("GetDpiForWindow")
	procGetDpiForSystem            = user32.NewProc("GetDpiForSystem")
)

func ensureDPI() {
	if procSetDpiCtx.Find() == nil {
		const dpiContextPMV2 = ^uintptr(3) // -4: DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
		_, _, _ = procSetDpiCtx.Call(dpiContextPMV2)
	}
}

func scaleForDPI(v int, dpi uint32) int {
	if dpi == 0 {
		dpi = 96
	}
	return (v*int(dpi) + 48) / 96
}

func windowDPI(hwnd uintptr) uint32 {
	if hwnd != 0 && procGetDpiForWindow.Find() == nil {
		if d, _, _ := procGetDpiForWindow.Call(hwnd); d > 0 {
			return uint32(d)
		}
	}
	if procGetDpiForSystem.Find() == nil {
		if d, _, _ := procGetDpiForSystem.Call(); d > 0 {
			return uint32(d)
		}
	}
	return 96
}

type winRect struct {
	Left, Top, Right, Bottom int32
}

type monitorInfo struct {
	CbSize    uint32
	RcMonitor winRect
	RcWork    winRect
	DwFlags   uint32
}

func defaultDesktopSize(workW, workH int, dpi uint32) (int, int) {
	if workW <= 0 || workH <= 0 {
		return scaleForDPI(1200, dpi), scaleForDPI(860, dpi)
	}
	// 按屏幕可用工作区动态比例计算，在 2560x1600 等高分屏上落在约 1600x1150~1200，同时适配小屏与超大屏
	targetW := workW * 63 / 100
	targetH := workH * 76 / 100
	minW := min(scaleForDPI(980, dpi), workW)
	minH := min(scaleForDPI(700, dpi), workH)
	maxW := min(max(1680, scaleForDPI(1600, dpi)), workW)
	maxH := min(max(1220, scaleForDPI(1180, dpi)), workH)
	if targetW < minW {
		targetW = minW
	}
	if targetH < minH {
		targetH = minH
	}
	if targetW > maxW {
		targetW = maxW
	}
	if targetH > maxH {
		targetH = maxH
	}
	// 为窗口阴影与任务栏边缘留出小幅余量（工作区本身已够大时）
	marginW := scaleForDPI(24, dpi)
	marginH := scaleForDPI(24, dpi)
	if workW > targetW+marginW && targetW < 1560 {
		targetW = min(1600, workW-marginW)
	}
	if workH > targetH+marginH && targetH < 1120 && workH >= 1200 {
		targetH = min(1160, workH-marginH)
	}
	return targetW, targetH
}

func setWinMode(hwnd uintptr, phone bool, phoneWidth int) {
	if hwnd == 0 {
		return
	}
	mon, _, _ := procMonitorFromWin.Call(hwnd, 2) // MONITOR_DEFAULTTONEAREST
	var mi monitorInfo
	mi.CbSize = uint32(unsafe.Sizeof(mi))
	if mon == 0 {
		return
	}
	r, _, _ := procGetMonitorInfoW.Call(mon, uintptr(unsafe.Pointer(&mi)))
	if r == 0 {
		return
	}
	workW := int(mi.RcWork.Right - mi.RcWork.Left)
	workH := int(mi.RcWork.Bottom - mi.RcWork.Top)
	if workW <= 0 || workH <= 0 {
		return
	}
	dpi := windowDPI(hwnd)
	var targetW, targetH int
	if phone {
		targetW, targetH = workH*60/100, workH
		if phoneWidth > 0 {
			targetW = scaleForDPI(phoneWidth, dpi)
		}
		targetW = min(targetW, workW)
	} else {
		targetW, targetH = defaultDesktopSize(workW, workH, dpi)
	}
	x := int(mi.RcWork.Left) + (workW-targetW)/2
	if phone {
		x = int(mi.RcWork.Left) + max(0, workW/4-targetW/2)
	}
	y := int(mi.RcWork.Top) + (workH-targetH)/2
	if zoomed, _, _ := procIsZoomed.Call(hwnd); zoomed != 0 {
		const swRestore = 9
		procShowWindow.Call(hwnd, swRestore)
	}
	const swpNoZOrder = 0x0004
	const swpNoActivate = 0x0010
	procSetWindowPos.Call(hwnd, 0, uintptr(x), uintptr(y), uintptr(targetW), uintptr(targetH), swpNoZOrder|swpNoActivate)
}

func setWinTop(hwnd uintptr, top bool) {
	if hwnd == 0 {
		return
	}
	const hwndTopMost = ^uintptr(0)
	const hwndNoTopMost = ^uintptr(1)
	const swpNoMove = 0x0002
	const swpNoSize = 0x0001
	const swpNoActivate = 0x0010
	after := hwndNoTopMost
	if top {
		after = hwndTopMost
	}
	procSetWindowPos.Call(hwnd, after, 0, 0, 0, 0, swpNoMove|swpNoSize|swpNoActivate)
}

func setWinOpacity(hwnd uintptr, alpha float64) {
	if hwnd == 0 {
		return
	}
	if alpha < 0.35 {
		alpha = 0.35
	}
	if alpha > 1.0 {
		alpha = 1.0
	}
	const gwlExStyle = ^uintptr(19) // -20 (GWL_EXSTYLE)
	const wsExLayered = 0x00080000
	const lwaAlpha = 0x02
	ex, _, _ := procGetWindowLongW.Call(hwnd, gwlExStyle)
	if alpha >= 0.999 {
		procSetLayeredWindowAttributes.Call(hwnd, 0, 255, lwaAlpha)
		procSetWindowLongW.Call(hwnd, gwlExStyle, ex&^uintptr(wsExLayered))
		return
	}
	if ex&wsExLayered == 0 {
		procSetWindowLongW.Call(hwnd, gwlExStyle, ex|wsExLayered)
	}
	a := byte(alpha*255 + 0.5)
	procSetLayeredWindowAttributes.Call(hwnd, 0, uintptr(a), lwaAlpha)
}

func dragWin(hwnd uintptr) {
	if hwnd == 0 {
		return
	}
	const wmNCLButtonDown = 0x00A1
	const htCaption = 2
	procReleaseCapture.Call()
	procSendMessageW.Call(hwnd, wmNCLButtonDown, htCaption, 0)
}

/** Show：打开窗口并阻塞到窗口关闭；系统缺少 WebView2 运行时时返回错误，由调用方改用浏览器 */
func Show(w Window) error {
	ensureDPI()
	dpi := windowDPI(0)
	initW, initH := w.Width, w.Height
	isDefaultDesktop := w.Width == 900 && w.Height == 600
	if isDefaultDesktop {
		initW, initH = 1600, 1150
	} else {
		initW, initH = scaleForDPI(initW, dpi), scaleForDPI(initH, dpi)
	}
	data := filepath.Join(os.Getenv("LOCALAPPDATA"), "PocketDesk", "WebView2")
	v := webview2.NewWithOptions(webview2.WebViewOptions{
		DataPath:      data,
		AutoFocus:     true,
		WindowOptions: webview2.WindowOptions{Title: w.Title, Width: uint(initW), Height: uint(initH), Center: true},
	})
	if v == nil {
		return errors.New("系统缺少 WebView2 运行时")
	}
	defer v.Destroy()
	hwnd := uintptr(v.Window())
	var phoneMode bool
	var phoneWidth int
	if isDefaultDesktop {
		setWinMode(hwnd, false, 0)
	}
	_ = v.Bind("pdWinSetMode", func(mode string) error {
		v.Dispatch(func() {
			phone := mode == "phone"
			if phoneMode && !phone {
				var rect winRect
				zoomed, _, _ := procIsZoomed.Call(hwnd)
				if ok, _, _ := procGetWindowRect.Call(hwnd, uintptr(unsafe.Pointer(&rect))); ok != 0 && zoomed == 0 {
					phoneWidth = int(rect.Right-rect.Left) * 96 / int(windowDPI(hwnd))
				}
			}
			phoneMode = phone
			setWinMode(hwnd, phone, phoneWidth)
		})
		return nil
	})
	_ = v.Bind("pdWinSetTop", func(top bool) error {
		v.Dispatch(func() { setWinTop(uintptr(v.Window()), top) })
		return nil
	})
	_ = v.Bind("pdWinSetOpacity", func(alpha float64) error {
		v.Dispatch(func() { setWinOpacity(uintptr(v.Window()), alpha) })
		return nil
	})
	_ = v.Bind("pdWinDrag", func() error {
		v.Dispatch(func() { dragWin(uintptr(v.Window())) })
		return nil
	})
	v.Navigate(w.URL)
	v.Run()
	return nil
}
