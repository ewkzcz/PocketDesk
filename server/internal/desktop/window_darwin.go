//go:build darwin

package desktop

/*
#cgo CFLAGS: -x objective-c -fobjc-arc
#cgo LDFLAGS: -framework Cocoa -framework WebKit
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

// 网页里的「选择文件」：窗口库自带的处理对象创建后即被释放（网页视图只弱引用它），这里换成常驻的实现
@interface PDUIDelegate : NSObject <WKUIDelegate>
@end

@implementation PDUIDelegate
- (void)webView:(WKWebView *)webView runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))completionHandler {
	NSOpenPanel *panel = [NSOpenPanel openPanel];
	panel.canChooseFiles = YES;
	panel.canChooseDirectories = parameters.allowsDirectories;
	panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
	[panel beginSheetModalForWindow:webView.window completionHandler:^(NSModalResponse r) {
		completionHandler(r == NSModalResponseOK ? panel.URLs : nil);
	}];
}
@end

static PDUIDelegate *pdDelegate;

static NSMenuItem *pdItem(NSMenu *menu, NSString *title, SEL action, NSString *key, NSEventModifierFlags mods) {
	NSMenuItem *it = [menu addItemWithTitle:title action:action keyEquivalent:key];
	it.keyEquivalentModifierMask = mods;
	return it;
}

// pdSetup：接管网页视图的文件选择，并建立菜单栏（「编辑」菜单让 ⌘C、⌘V、⌘X、⌘A、⌘Z 在网页里生效）
static void pdSetup(void *win) {
	NSWindow *w = (__bridge NSWindow *)win;
	w.minSize = NSMakeSize(340, 480);
	[w center];
	if ([w.contentView isKindOfClass:[WKWebView class]]) {
		if (!pdDelegate) pdDelegate = [PDUIDelegate new];
		((WKWebView *)w.contentView).UIDelegate = pdDelegate;
	}
	NSEventModifierFlags cmd = NSEventModifierFlagCommand;
	NSMenu *bar = [NSMenu new];
	// 应用菜单
	NSMenu *app = [NSMenu new];
	pdItem(app, @"隐藏 PocketDesk", @selector(hide:), @"h", cmd);
	pdItem(app, @"隐藏其他", @selector(hideOtherApplications:), @"h", cmd | NSEventModifierFlagOption);
	[app addItem:[NSMenuItem separatorItem]];
	pdItem(app, @"退出 PocketDesk", @selector(terminate:), @"q", cmd);
	[bar addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = app;
	// 编辑菜单
	NSMenu *edit = [[NSMenu alloc] initWithTitle:@"编辑"];
	pdItem(edit, @"撤销", @selector(undo:), @"z", cmd);
	pdItem(edit, @"重做", @selector(redo:), @"z", cmd | NSEventModifierFlagShift);
	[edit addItem:[NSMenuItem separatorItem]];
	pdItem(edit, @"剪切", @selector(cut:), @"x", cmd);
	pdItem(edit, @"复制", @selector(copy:), @"c", cmd);
	pdItem(edit, @"粘贴", @selector(paste:), @"v", cmd);
	pdItem(edit, @"粘贴并匹配样式", @selector(pasteAsPlainText:), @"v", cmd | NSEventModifierFlagOption | NSEventModifierFlagShift);
	pdItem(edit, @"全选", @selector(selectAll:), @"a", cmd);
	[bar addItemWithTitle:@"编辑" action:nil keyEquivalent:@""].submenu = edit;
	// 窗口菜单
	NSMenu *win2 = [[NSMenu alloc] initWithTitle:@"窗口"];
	pdItem(win2, @"最小化", @selector(performMiniaturize:), @"m", cmd);
	pdItem(win2, @"关闭窗口", @selector(performClose:), @"w", cmd);
	[bar addItemWithTitle:@"窗口" action:nil keyEquivalent:@""].submenu = win2;
	[NSApplication sharedApplication].mainMenu = bar;
}

static void pdSetWindowMode(void *win, int phone) {
	NSWindow *w = (__bridge NSWindow *)win;
	if (!w) return;
	NSScreen *scr = w.screen ?: [NSScreen mainScreen];
	if (!scr) return;
	NSRect vf = scr.visibleFrame;
	CGFloat targetW = phone ? 400.0 : 900.0;
	CGFloat targetH = phone ? 760.0 : 600.0;
	if (targetW > vf.size.width) targetW = vf.size.width;
	if (targetH > vf.size.height) targetH = vf.size.height;
	CGFloat x;
	if (phone) {
		x = vf.origin.x + vf.size.width * 0.25 - targetW * 0.5;
		if (x < vf.origin.x) x = vf.origin.x;
		if (x + targetW > vf.origin.x + vf.size.width) x = vf.origin.x + vf.size.width - targetW;
	} else {
		x = vf.origin.x + (vf.size.width - targetW) * 0.5;
	}
	CGFloat y = vf.origin.y + (vf.size.height - targetH) * 0.5;
	[w setFrame:NSMakeRect(x, y, targetW, targetH) display:YES animate:YES];
}

static void pdSetWindowTop(void *win, int top) {
	NSWindow *w = (__bridge NSWindow *)win;
	if (!w) return;
	w.level = top ? NSFloatingWindowLevel : NSNormalWindowLevel;
}

static void pdSetWindowOpacity(void *win, double alpha) {
	NSWindow *w = (__bridge NSWindow *)win;
	if (!w) return;
	if (alpha < 0.35) alpha = 0.35;
	if (alpha > 1.0) alpha = 1.0;
	w.alphaValue = alpha;
}

static void pdDragWindow(void *win) {
	NSWindow *w = (__bridge NSWindow *)win;
	if (!w) return;
	NSEvent *ev = [NSApp currentEvent];
	if (ev && ev.type == NSEventTypeLeftMouseDown) {
		[w performWindowDragWithEvent:ev];
	}
}
*/
import "C"

import (
	"runtime"

	webview "github.com/webview/webview_go"
)

/** init：macOS 的窗口只能在主线程创建和运行，把主协程固定在主线程上 */
func init() { runtime.LockOSThread() }

/** Show：打开窗口并阻塞到窗口关闭 */
func Show(w Window) error {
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
