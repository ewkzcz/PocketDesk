//go:build darwin

/**
 * 控制状态浮条：独立于主窗口的置顶小窗，可以在整个电脑屏幕任意拖动，点「立即断开」立刻收回控制权。
 */
package desktop

/*
#cgo CFLAGS: -x objective-c -fobjc-arc
#cgo LDFLAGS: -framework Cocoa
#import <Cocoa/Cocoa.h>

static NSPanel *pdBarPanel = nil;
static NSTextField *pdBarLabel = nil;
static int pdBarRevoked = 0;

@interface PDBarDragView : NSView
@end

@implementation PDBarDragView
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event { [self.window performWindowDragWithEvent:event]; }
@end

@interface PDBarTarget : NSObject
@end

@implementation PDBarTarget
- (void)revoke:(id)sender { pdBarRevoked = 1; }
@end

static PDBarTarget *pdBarTarget = nil;

static void pdBarUpdate(NSString *text) {
	if (pdBarLabel && text) pdBarLabel.stringValue = text;
}

// pdBarBuild：建立无边框、置顶、圆角的小窗，默认停在主屏顶部中间
static void pdBarBuild(const char *text) {
	CGFloat w = 400, h = 46;
	NSRect frame = NSMakeRect(0, 0, w, h);
	pdBarPanel = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
	pdBarPanel.level = NSFloatingWindowLevel;
	pdBarPanel.opaque = NO;
	pdBarPanel.backgroundColor = [NSColor clearColor];
	pdBarPanel.hasShadow = YES;
	pdBarPanel.movableByWindowBackground = YES;
	pdBarPanel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;

	PDBarDragView *content = [[PDBarDragView alloc] initWithFrame:frame];
	content.wantsLayer = YES;
	content.layer.cornerRadius = h / 2;
	content.layer.borderWidth = 1;
	content.layer.borderColor = [NSColor controlAccentColor].CGColor;
	content.layer.backgroundColor = [NSColor controlBackgroundColor].CGColor;
	pdBarPanel.contentView = content;

	pdBarLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(18, 0, w - 18 - 108, h)];
	pdBarLabel.editable = NO;
	pdBarLabel.selectable = NO;
	pdBarLabel.bezeled = NO;
	pdBarLabel.drawsBackground = NO;
	pdBarLabel.refusesFirstResponder = YES;
	pdBarLabel.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
	pdBarLabel.textColor = [NSColor labelColor];
	pdBarUpdate(text ? [NSString stringWithUTF8String:text] : @"");
	[content addSubview:pdBarLabel];

	NSButton *btn = [[NSButton alloc] initWithFrame:NSMakeRect(w - 100, (h - 28) / 2, 88, 28)];
	btn.title = @"立即断开";
	btn.bezelStyle = NSBezelStyleRounded;
	btn.controlSize = NSControlSizeSmall;
	btn.target = pdBarTarget;
	btn.action = @selector(revoke:);
	btn.contentTintColor = [NSColor systemRedColor];
	[content addSubview:btn];

	NSScreen *scr = [NSScreen mainScreen];
	NSRect vf = scr ? scr.visibleFrame : NSMakeRect(0, 0, 1440, 900);
	CGFloat x = vf.origin.x + (vf.size.width - w) / 2;
	CGFloat y = vf.origin.y + vf.size.height - h - 2;
	[pdBarPanel setFrameOrigin:NSMakePoint(x, y)];
	[pdBarPanel orderFrontRegardless];
}

// pdBarRun：主线程上建窗并进入事件循环，阻塞到关闭
static void pdBarRun(const char *text) {
	[NSApplication sharedApplication];
	[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
	pdBarTarget = [PDBarTarget new];
	pdBarBuild(text);
	[NSApp run];
}

// pdBarSetText：任意线程调用的文字更新，切回主线程改控件
static void pdBarSetText(const char *text) {
	if (!text) return;
	NSString *s = [NSString stringWithUTF8String:text];
	dispatch_async(dispatch_get_main_queue(), ^{ pdBarUpdate(s); });
}

static int pdBarRevokedFlag(void) { return pdBarRevoked; }

// pdBarStop：关闭窗口并结束事件循环
static void pdBarStop(void) {
	dispatch_async(dispatch_get_main_queue(), ^{
		if (pdBarPanel) {
			[pdBarPanel orderOut:nil];
			pdBarPanel = nil;
			pdBarLabel = nil;
		}
		[NSApp stop:nil];
		NSEvent *e = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0];
		[NSApp postEvent:e atStart:YES];
	});
}
*/
import "C"

import "unsafe"

/** RunControlBar：显示独立置顶的控制状态浮条，阻塞到浮条关闭 */
func RunControlBar(text string) error {
	c := C.CString(text)
	defer C.free(unsafe.Pointer(c))
	C.pdBarRun(c)
	return nil
}

/** SetControlBarText：更新浮条上的说明文字，可在任意协程调用 */
func SetControlBarText(text string) {
	c := C.CString(text)
	C.pdBarSetText(c)
	C.free(unsafe.Pointer(c))
}

/** ControlBarRevoked：浮条上的「立即断开」是否已被点击 */
func ControlBarRevoked() bool { return C.pdBarRevokedFlag() != 0 }

/** CloseControlBar：关闭浮条 */
func CloseControlBar() { C.pdBarStop() }
