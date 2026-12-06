//go:build darwin

package desktop

/*
#cgo CFLAGS: -x objective-c -fobjc-arc
#cgo LDFLAGS: -framework Cocoa -framework WebKit
void pdSetup(void *win);
void pdSetWindowMode(void *win, int phone);
void pdSetWindowTop(void *win, int top);
void pdSetWindowOpacity(void *win, double alpha);
void pdDragWindow(void *win);
int pdShowCloseAlert(int active);
void pdHideMainWindow(void);
*/
import "C"

import (
	"context"
	"encoding/json"
	"net/http"
	"runtime"
	"strings"
	"time"

	webview "github.com/webview/webview_go"
)

/** init：macOS 的窗口只能在主线程创建和运行，把主协程固定在主线程上 */
func init() { runtime.LockOSThread() }

var (
	closeBase string
	closeKey  string
)

/**
 * pdCloseWindowDecision：关闭窗口前判断是否有未完成任务
 *
 * 处理流程：
 * 1、向本机管理接口查询 AI 会话、文档问答和待发文件
 * 2、有任务时弹三选一：完全关闭 / 后台执行 / 取消
 * 3、没有任务时二次确认；完全关闭会同时停掉后台服务
 */
//export pdCloseWindowDecision
func pdCloseWindowDecision() C.int {
	choice := int(C.pdShowCloseAlert(C.int(boolInt(closeActivity()))))
	if choice == 1 {
		quitService()
		return 1
	}
	if choice == 2 {
		C.pdHideMainWindow()
		return 0
	}
	return 0
}

func boolInt(v bool) int {
	if v {
		return 1
	}
	return 0
}

/** closeActivity：查询是否有未完成的 AI 对话或文件传输；查询失败时按有任务处理 */
func closeActivity() bool {
	if closeBase == "" {
		return true
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, strings.TrimRight(closeBase, "/")+"/admin/api/activity", nil)
	if err != nil {
		return true
	}
	req.Header.Set("X-PD-Key", closeKey)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return true
	}
	defer res.Body.Close()
	var d struct {
		ActiveSessions      []json.RawMessage `json:"activeSessions"`
		PendingTransfers    int               `json:"pendingTransfers"`
		ActiveDocumentChats int               `json:"activeDocumentChats"`
	}
	if json.NewDecoder(res.Body).Decode(&d) != nil {
		return true
	}
	return len(d.ActiveSessions) > 0 || d.PendingTransfers > 0 || d.ActiveDocumentChats > 0
}

/** quitService：完全关闭时通知后台服务退出 */
func quitService() {
	if closeBase == "" {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, strings.TrimRight(closeBase, "/")+"/admin/api/quit", nil)
	if err != nil {
		return
	}
	req.Header.Set("X-PD-Key", closeKey)
	if res, err := http.DefaultClient.Do(req); err == nil {
		res.Body.Close()
	}
}

/** Show：打开窗口并阻塞到窗口关闭 */
func Show(w Window) error {
	closeBase, closeKey = w.AdminBase, w.AdminKey
	v := webview.New(false)
	defer v.Destroy()
	v.SetTitle(w.Title)
	v.SetSize(w.Width, w.Height, webview.HintNone)
	C.pdSetup(v.Window())
	_ = v.Bind("pdWinSetMode", func(mode string) error {
		phone := 0
		if mode == "phone" {
			phone = 1
		}
		v.Dispatch(func() { C.pdSetWindowMode(v.Window(), C.int(phone)) })
		return nil
	})
	_ = v.Bind("pdWinSetTop", func(top bool) error {
		flag := 0
		if top {
			flag = 1
		}
		v.Dispatch(func() { C.pdSetWindowTop(v.Window(), C.int(flag)) })
		return nil
	})
	_ = v.Bind("pdWinSetOpacity", func(alpha float64) error {
		v.Dispatch(func() { C.pdSetWindowOpacity(v.Window(), C.double(alpha)) })
		return nil
	})
	_ = v.Bind("pdWinDrag", func() error {
		C.pdDragWindow(v.Window())
		return nil
	})
	v.Navigate(w.URL)
	v.Run()
	return nil
}
