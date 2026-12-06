#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

// 由 Go 侧判断当前有没有未完成的 AI 对话 / 文件传输
extern int pdCloseWindowDecision(void);

static NSWindow *pdMainWindow;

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

// pdWindowShouldClose：接管窗口关闭按钮；返回 NO 时窗口保持打开
static BOOL pdWindowShouldClose(id self, SEL _cmd, id sender) {
	return pdCloseWindowDecision() != 0;
}

// pdHideMainWindow：后台执行时只收起窗口，保留应用进程，方便从 Dock 重新打开
void pdHideMainWindow(void) {
	if (pdMainWindow) [pdMainWindow orderOut:nil];
}

// pdReopen：点 Dock 图标或 open -a 时把隐藏的主窗口重新显示出来
static BOOL pdReopen(id self, SEL _cmd, NSApplication *app, BOOL hasVisibleWindows) {
	if (pdMainWindow) {
		[pdMainWindow makeKeyAndOrderFront:nil];
		[NSApp activateIgnoringOtherApps:YES];
	}
	return YES;
}

// pdShowCloseAlert：有任务时三选一，没有任务时二次确认
int pdShowCloseAlert(int active) {
	[NSApp activateIgnoringOtherApps:YES];
	NSAlert *alert = [NSAlert new];
	alert.alertStyle = NSAlertStyleWarning;
	if (active) {
		alert.messageText = @"还有任务正在运行";
		alert.informativeText = @"有 AI 对话或文件传输尚未完成。";
		[alert addButtonWithTitle:@"完全关闭"];
		[alert addButtonWithTitle:@"后台执行"];
		[alert addButtonWithTitle:@"取消"];
		NSModalResponse r = [alert runModal];
		if (r == NSAlertFirstButtonReturn) return 1;
		if (r == NSAlertSecondButtonReturn) return 2;
		return 0;
	}
	alert.messageText = @"确定退出 PocketDesk？";
	alert.informativeText = @"退出后会同时关闭电脑端服务。";
	[alert addButtonWithTitle:@"完全退出"];
	[alert addButtonWithTitle:@"取消"];
	return [alert runModal] == NSAlertFirstButtonReturn ? 1 : 0;
}

// pdSetup：接管网页视图的文件选择，并建立菜单栏（「编辑」菜单让 ⌘C、⌘V、⌘X、⌘A、⌘Z 在网页里生效）
void pdSetup(void *win) {
	NSWindow *w = (__bridge NSWindow *)win;
	pdMainWindow = w;
	w.minSize = NSMakeSize(340, 480);
	[w center];
	if ([w.contentView isKindOfClass:[WKWebView class]]) {
		if (!pdDelegate) pdDelegate = [PDUIDelegate new];
		((WKWebView *)w.contentView).UIDelegate = pdDelegate;
	}
	// 给窗口库自带 delegate 补上 windowShouldClose，关闭按钮先询问再决定
	id del = w.delegate;
	if (del) {
		Class cls = object_getClass(del);
		class_addMethod(cls, @selector(windowShouldClose:), (IMP)pdWindowShouldClose, "c@:@");
	}
	id appDel = [NSApp delegate];
	if (appDel) {
		class_addMethod(object_getClass(appDel), @selector(applicationShouldHandleReopen:hasVisibleWindows:), (IMP)pdReopen, "c@:@c");
	}
	NSEventModifierFlags cmd = NSEventModifierFlagCommand;
	NSMenu *bar = [NSMenu new];
	// 应用菜单
	NSMenu *app = [NSMenu new];
	pdItem(app, @"隐藏 PocketDesk", @selector(hide:), @"h", cmd);
	pdItem(app, @"隐藏其他", @selector(hideOtherApplications:), @"h", cmd | NSEventModifierFlagOption);
	[app addItem:[NSMenuItem separatorItem]];
	NSMenuItem *quitItem = pdItem(app, @"退出 PocketDesk", @selector(performClose:), @"q", cmd);
	quitItem.target = w;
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

void pdSetWindowMode(void *win, int phone) {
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

void pdSetWindowTop(void *win, int top) {
	NSWindow *w = (__bridge NSWindow *)win;
	if (!w) return;
	w.level = top ? NSFloatingWindowLevel : NSNormalWindowLevel;
}

void pdSetWindowOpacity(void *win, double alpha) {
	NSWindow *w = (__bridge NSWindow *)win;
	if (!w) return;
	if (alpha < 0.35) alpha = 0.35;
	if (alpha > 1.0) alpha = 1.0;
	w.alphaValue = alpha;
}

void pdDragWindow(void *win) {
	NSWindow *w = (__bridge NSWindow *)win;
	if (!w) return;
	NSEvent *ev = [NSApp currentEvent];
	if (ev && ev.type == NSEventTypeLeftMouseDown) {
		[w performWindowDragWithEvent:ev];
	}
}
