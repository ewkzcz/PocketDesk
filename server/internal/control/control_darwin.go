//go:build darwin

/**
 * macOS 电脑控制驱动：基于 CoreGraphics / AppKit / ApplicationServices / ScreenCaptureKit 实现。
 */
package control

/*
#cgo CFLAGS: -x objective-c -fobjc-arc -Wno-deprecated-declarations
#cgo LDFLAGS: -framework Cocoa -framework CoreGraphics -framework ApplicationServices -framework Carbon -framework ScreenCaptureKit -framework CoreFoundation

#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <dlfcn.h>

static const int64_t kPDUserData = 0x50444354; // "PDCT"

static void pdEnsureNoDock(void) {
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		[NSApplication sharedApplication];
		[NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
	});
}

static char* pdDupNSString(NSString *s) {
	if (!s) return strdup("");
	const char *u = [s UTF8String];
	return u ? strdup(u) : strdup("");
}

static char* pdJSONString(id obj) {
	if (!obj) return strdup("{}");
	NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
	if (!d) return strdup("{}");
	NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
	return pdDupNSString(s);
}

// 辅助功能是否可用：授权后 TCC 偶发仍返回 false，用一次只读的系统级查询复核
static int pdAccessibilityOK(void) {
	if (AXIsProcessTrusted()) return 1;
	AXUIElementRef sys = AXUIElementCreateSystemWide();
	if (!sys) return 0;
	CFTypeRef focused = NULL;
	AXError err = AXUIElementCopyAttributeValue(sys, kAXFocusedApplicationAttribute, &focused);
	if (focused) CFRelease(focused);
	CFRelease(sys);
	return err != kAXErrorAPIDisabled && err != kAXErrorNotImplemented;
}

static char* pdStatusJSON(void) {
	pdEnsureNoDock();
	BOOL ax = pdAccessibilityOK() != 0;
	BOOL scr = CGPreflightScreenCaptureAccess();
	BOOL secInput = IsSecureEventInputEnabled();
	BOOL locked = NO;
	CFDictionaryRef sess = CGSessionCopyCurrentDictionary();
	if (sess) {
		id val = [(__bridge NSDictionary *)sess objectForKey:@"CGSSessionScreenIsLocked"];
		if ([val respondsToSelector:@selector(boolValue)]) {
			locked = [val boolValue];
		}
		CFRelease(sess);
	}
	return pdJSONString(@{
		@"accessibility": @(ax),
		@"screen": @(scr),
		@"secureInput": @(secInput),
		@"locked": @(locked),
	});
}

static void pdRequestPermission(int kind) {
	pdEnsureNoDock();
	if (kind == 1) {
		NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
		AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
	} else if (kind == 2) {
		CGRequestScreenCaptureAccess();
	}
}

static char* pdDisplaysJSON(void) {
	uint32_t maxD = 16;
	CGDirectDisplayID ids[16];
	uint32_t count = 0;
	if (CGGetActiveDisplayList(maxD, ids, &count) != kCGErrorSuccess) {
		return strdup("[]");
	}
	CGDirectDisplayID mainId = CGMainDisplayID();
	NSMutableArray *arr = [NSMutableArray arrayWithCapacity:count];
	for (uint32_t i = 0; i < count; i++) {
		CGDirectDisplayID did = ids[i];
		CGRect b = CGDisplayBounds(did);
		double scale = 1.0;
		CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
		if (mode) {
			size_t pw = CGDisplayModeGetPixelWidth(mode);
			if (b.size.width > 0 && pw > 0) {
				scale = (double)pw / b.size.width;
			}
			CGDisplayModeRelease(mode);
		}
		BOOL isPrimary = (did == mainId);
		[arr addObject:@{
			@"id": [NSString stringWithFormat:@"%u", did],
			@"name": isPrimary ? @"主显示器" : [NSString stringWithFormat:@"显示器 %u", i + 1],
			@"x": @((int)llround(b.origin.x)),
			@"y": @((int)llround(b.origin.y)),
			@"width": @((int)llround(b.size.width)),
			@"height": @((int)llround(b.size.height)),
			@"scale": @(scale),
			@"primary": isPrimary ? @YES : @NO,
		}];
	}
	return pdJSONString(arr);
}

static void pdCursorPos(double *x, double *y) {
	CGEventRef ev = CGEventCreate(NULL);
	if (ev) {
		CGPoint pt = CGEventGetLocation(ev);
		*x = pt.x;
		*y = pt.y;
		CFRelease(ev);
	}
}

static void pdMoveMouse(double x, double y) {
	CGPoint pt = CGPointMake(x, y);
	BOOL leftDown = CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft);
	CGEventType type = leftDown ? kCGEventLeftMouseDragged : kCGEventMouseMoved;
	CGEventRef ev = CGEventCreateMouseEvent(NULL, type, pt, kCGMouseButtonLeft);
	if (ev) {
		CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPDUserData);
		CGEventPost(kCGHIDEventTap, ev);
		CFRelease(ev);
	}
}

static void pdMouseButton(int btn, int down) {
	double x = 0, y = 0;
	pdCursorPos(&x, &y);
	CGPoint pt = CGPointMake(x, y);
	CGMouseButton mb = kCGMouseButtonLeft;
	CGEventType et = down ? kCGEventLeftMouseDown : kCGEventLeftMouseUp;
	if (btn == 1) {
		mb = kCGMouseButtonRight;
		et = down ? kCGEventRightMouseDown : kCGEventRightMouseUp;
	} else if (btn == 2) {
		mb = kCGMouseButtonCenter;
		et = down ? kCGEventOtherMouseDown : kCGEventOtherMouseUp;
	}
	CGEventRef ev = CGEventCreateMouseEvent(NULL, et, pt, mb);
	if (ev) {
		CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPDUserData);
		CGEventPost(kCGHIDEventTap, ev);
		CFRelease(ev);
	}
}

static void pdScroll(int dx, int dy) {
	CGEventRef ev = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, (int32_t)dy, (int32_t)dx);
	if (ev) {
		CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPDUserData);
		CGEventPost(kCGHIDEventTap, ev);
		CFRelease(ev);
	}
}

static void pdKeyEvent(uint16_t keycode, int down, uint64_t flags) {
	CGEventRef ev = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)keycode, down != 0);
	if (ev) {
		CGEventSetFlags(ev, (CGEventFlags)flags);
		CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPDUserData);
		CGEventPost(kCGHIDEventTap, ev);
		CFRelease(ev);
	}
}

static void pdClearModifiers(void) {
	CGEventRef ev = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)0, false);
	if (ev) {
		CGEventSetFlags(ev, 0);
		CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kPDUserData);
		CGEventPost(kCGHIDEventTap, ev);
		CFRelease(ev);
	}
}

static void pdTypeUTF16(const UniChar *chars, int len) {
	if (!chars || len <= 0) return;
	for (int off = 0; off < len; off += 16) {
		int n = len - off;
		if (n > 16) n = 16;
		CGEventRef down = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)0, true);
		if (down) {
			CGEventSetFlags(down, 0);
			CGEventKeyboardSetUnicodeString(down, (UniCharCount)n, chars + off);
			CGEventSetIntegerValueField(down, kCGEventSourceUserData, kPDUserData);
			CGEventPost(kCGHIDEventTap, down);
			CFRelease(down);
		}
		CGEventRef up = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)0, false);
		if (up) {
			CGEventSetFlags(up, 0);
			CGEventKeyboardSetUnicodeString(up, (UniCharCount)n, chars + off);
			CGEventSetIntegerValueField(up, kCGEventSourceUserData, kPDUserData);
			CGEventPost(kCGHIDEventTap, up);
			CFRelease(up);
		}
	}
}

static void pdPasteUTF8(const char *utf8) {
	if (!utf8) return;
	NSString *text = [NSString stringWithUTF8String:utf8];
	if (!text) return;
	NSPasteboard *pb = [NSPasteboard generalPasteboard];
	[pb clearContents];
	[pb setString:text forType:NSPasteboardTypeString];
	pdKeyEvent((uint16_t)kVK_ANSI_V, 1, (uint64_t)kCGEventFlagMaskCommand);
	pdKeyEvent((uint16_t)kVK_ANSI_V, 0, (uint64_t)kCGEventFlagMaskCommand);
	pdClearModifiers();
}

static void pdSetClipboardFiles(const char *utf8) {
	if (!utf8) return;
	NSString *raw = [NSString stringWithUTF8String:utf8];
	if (!raw) return;
	NSMutableArray<NSURL *> *urls = [NSMutableArray array];
	for (NSString *item in [raw componentsSeparatedByString:@"\x1e"]) {
		if (item.length > 0) {
			[urls addObject:[NSURL fileURLWithPath:item]];
		}
	}
	if (urls.count == 0) return;
	NSPasteboard *pb = [NSPasteboard generalPasteboard];
	[pb clearContents];
	[pb writeObjects:urls];
}

// pdWindowsCGJSON：没有辅助功能权限时的兜底，只列当前屏幕上的窗口
static char* pdWindowsCGJSON(void) {
	pdEnsureNoDock();
	pid_t frontPID = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
	CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
	if (!list) return strdup("[]");
	NSArray *wins = (__bridge_transfer NSArray *)list;
	NSMutableArray *out = [NSMutableArray array];
	for (NSDictionary *w in wins) {
		NSInteger layer = [w[(__bridge NSString *)kCGWindowLayer] integerValue];
		if (layer != 0) continue;
		NSDictionary *bounds = w[(__bridge NSString *)kCGWindowBounds];
		double ww = [bounds[@"Width"] doubleValue];
		double wh = [bounds[@"Height"] doubleValue];
		if (ww < 60 || wh < 40) continue;
		pid_t pid = (pid_t)[w[(__bridge NSString *)kCGWindowOwnerPID] intValue];
		if (pid == NSProcessInfo.processInfo.processIdentifier) continue;
		NSString *app = w[(__bridge NSString *)kCGWindowOwnerName] ?: @"";
		if ([app isEqualToString:@"Dock"] || [app isEqualToString:@"Window Server"]) continue;
		NSString *title = w[(__bridge NSString *)kCGWindowName] ?: @"";
		NSNumber *num = w[(__bridge NSString *)kCGWindowNumber] ?: @(0);
		BOOL active = (pid == frontPID) && (out.count == 0 || title.length > 0);
		[out addObject:@{
			@"id": [NSString stringWithFormat:@"%d:%@", pid, num],
			@"pid": @(pid),
			@"app": app,
			@"title": title.length > 0 ? title : app,
			@"x": @((int)llround([bounds[@"X"] doubleValue])),
			@"y": @((int)llround([bounds[@"Y"] doubleValue])),
			@"width": @((int)llround(ww)),
			@"height": @((int)llround(wh)),
			@"active": active ? @YES : @NO,
			@"minimized": @NO,
			@"uipiBlocked": @NO,
			@"displayId": @"",
		}];
	}
	return pdJSONString(out);
}

// pdWindowsJSON：用辅助功能枚举所有应用窗口（含最小化与其他桌面），可整机切换
static char* pdWindowsJSON(void) {
	pdEnsureNoDock();
	NSWorkspace *space = NSWorkspace.sharedWorkspace;
	pid_t frontPID = space.frontmostApplication.processIdentifier;
	// 按前台到后台排一次应用顺序，切窗口时跟着屏幕叠放顺序走
	NSMutableDictionary *zByPid = [NSMutableDictionary dictionary];
	CFArrayRef zlist = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
	if (zlist) {
		NSArray *zwins = (__bridge_transfer NSArray *)zlist;
		NSInteger z = 0;
		for (NSDictionary *zw in zwins) {
			pid_t zp = (pid_t)[zw[(__bridge NSString *)kCGWindowOwnerPID] intValue];
			if (zp > 0 && !zByPid[@(zp)]) zByPid[@(zp)] = @(z);
			z++;
		}
	}
	NSMutableArray *out = [NSMutableArray array];
	if (pdAccessibilityOK()) {
		NSMutableArray *front = [NSMutableArray array];
		NSMutableArray *others = [NSMutableArray array];
		for (NSRunningApplication *app in space.runningApplications) {
			if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
			if (app.terminated) continue;
			pid_t pid = app.processIdentifier;
			if (pid == NSProcessInfo.processInfo.processIdentifier) continue;
			NSString *bundleID = app.bundleIdentifier;
			NSString *selfBundle = NSBundle.mainBundle.bundleIdentifier;
			if (bundleID && selfBundle && [bundleID isEqualToString:selfBundle]) continue;
			NSString *appName = app.localizedName ?: @"";
			AXUIElementRef appRef = AXUIElementCreateApplication(pid);
			if (!appRef) continue;
			BOOL added = NO;
			CFTypeRef winsRef = NULL;
			if (AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute, &winsRef) == kAXErrorSuccess && winsRef) {
				NSArray *wins = (__bridge_transfer NSArray *)winsRef;
				NSInteger count = (NSInteger)wins.count;
				// 先找出该应用的当前窗口：聚焦窗口优先，其次主窗口，最后取第一个
				NSInteger focusIdx = -1, mainIdx = -1;
				for (NSInteger i = 0; i < count; i++) {
					AXUIElementRef win = (__bridge AXUIElementRef)wins[(NSUInteger)i];
					CFTypeRef fRef = NULL;
					if (AXUIElementCopyAttributeValue(win, kAXFocusedAttribute, &fRef) == kAXErrorSuccess && fRef) {
						if (CFBooleanGetValue((CFBooleanRef)fRef)) focusIdx = i;
						CFRelease(fRef);
					}
					CFTypeRef mRef = NULL;
					if (AXUIElementCopyAttributeValue(win, kAXMainAttribute, &mRef) == kAXErrorSuccess && mRef) {
						if (CFBooleanGetValue((CFBooleanRef)mRef) && mainIdx < 0) mainIdx = i;
						CFRelease(mRef);
					}
				}
				NSInteger activeIdx = 0;
				if (focusIdx >= 0) {
					activeIdx = focusIdx;
				} else if (mainIdx >= 0) {
					activeIdx = mainIdx;
				}
				for (NSInteger i = 0; i < count; i++) {
					AXUIElementRef win = (__bridge AXUIElementRef)wins[(NSUInteger)i];
					NSString *title = @"";
					CFTypeRef tRef = NULL;
					if (AXUIElementCopyAttributeValue(win, kAXTitleAttribute, &tRef) == kAXErrorSuccess && tRef) {
						title = (__bridge_transfer NSString *)tRef;
					}
					CGPoint pos = CGPointZero;
					CGSize size = CGSizeZero;
					CFTypeRef pRef = NULL;
					if (AXUIElementCopyAttributeValue(win, kAXPositionAttribute, &pRef) == kAXErrorSuccess && pRef) {
						AXValueGetValue((AXValueRef)pRef, kAXValueCGPointType, &pos);
						CFRelease(pRef);
					}
					CFTypeRef sRef = NULL;
					if (AXUIElementCopyAttributeValue(win, kAXSizeAttribute, &sRef) == kAXErrorSuccess && sRef) {
						AXValueGetValue((AXValueRef)sRef, kAXValueCGSizeType, &size);
						CFRelease(sRef);
					}
					if (size.width < 60 || size.height < 40) continue;
					BOOL minimized = NO;
					CFTypeRef minRef = NULL;
					if (AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute, &minRef) == kAXErrorSuccess && minRef) {
						minimized = CFBooleanGetValue((CFBooleanRef)minRef);
						CFRelease(minRef);
					}
					BOOL active = (pid == frontPID) && (i == activeIdx);
					NSDictionary *row = @{
						@"id": [NSString stringWithFormat:@"%d:%ld", pid, (long)i],
						@"pid": @(pid),
						@"app": appName,
						@"title": title.length > 0 ? title : appName,
						@"x": @((int)llround(pos.x)),
						@"y": @((int)llround(pos.y)),
						@"width": @((int)llround(size.width)),
						@"height": @((int)llround(size.height)),
						@"active": active ? @YES : @NO,
						@"minimized": minimized ? @YES : @NO,
						@"uipiBlocked": @NO,
						@"displayId": @"",
					};
					added = YES;
					if (pid == frontPID) {
						[front addObject:row];
					} else {
						[others addObject:row];
					}
				}
			}
			if (!added) {
				NSDictionary *row = @{
					@"id": [NSString stringWithFormat:@"%d:-1", pid],
					@"pid": @(pid),
					@"app": appName,
					@"title": appName,
					@"x": @0,
					@"y": @0,
					@"width": @0,
					@"height": @0,
					@"active": @NO,
					@"minimized": @NO,
					@"uipiBlocked": @NO,
					@"displayId": @"",
				};
				if (pid == frontPID) {
					[front addObject:row];
				} else {
					[others addObject:row];
				}
			}
			CFRelease(appRef);
		}
		[others sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
			NSNumber *za = zByPid[a[@"pid"]];
			NSNumber *zb = zByPid[b[@"pid"]];
			NSInteger va = za ? za.integerValue : 99999;
			NSInteger vb = zb ? zb.integerValue : 99999;
			if (va != vb) return va < vb ? NSOrderedAscending : NSOrderedDescending;
			return [a[@"app"] localizedCompare:b[@"app"]];
		}];
		[out addObjectsFromArray:front];
		[out addObjectsFromArray:others];
	}
	if (out.count == 0) return pdWindowsCGJSON();
	return pdJSONString(out);
}

static int pdFocusWindow(int pid, long index, const char *titleCStr) {
	pdEnsureNoDock();
	NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)pid];
	if (!app || app.terminated) return 1;
	int rc = 1;
	AXUIElementRef appRef = AXUIElementCreateApplication((pid_t)pid);
	if (appRef) {
		// macOS 14 起前台激活要显式置 AXFrontmost，否则只抬窗不换前台应用
		AXUIElementSetAttributeValue(appRef, kAXFrontmostAttribute, kCFBooleanTrue);
		CFTypeRef winsRef = NULL;
		if (AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute, &winsRef) == kAXErrorSuccess && winsRef) {
			NSArray *wins = (__bridge_transfer NSArray *)winsRef;
			AXUIElementRef target = NULL;
			if (index >= 0 && index < (long)wins.count) {
				target = (__bridge AXUIElementRef)wins[(NSUInteger)index];
			} else if (titleCStr) {
				NSString *want = [NSString stringWithUTF8String:titleCStr];
				for (id item in wins) {
					AXUIElementRef w = (__bridge AXUIElementRef)item;
					CFTypeRef tRef = NULL;
					if (AXUIElementCopyAttributeValue(w, kAXTitleAttribute, &tRef) == kAXErrorSuccess && tRef) {
						NSString *t = (__bridge_transfer NSString *)tRef;
						if (want.length > 0 && [t isEqualToString:want]) {
							target = w;
							break;
						}
					}
				}
			}
			if (!target && wins.count > 0) target = (__bridge AXUIElementRef)wins.firstObject;
			if (target) {
				AXUIElementSetAttributeValue(target, kAXMinimizedAttribute, kCFBooleanFalse);
				BOOL isMain = NO;
				CFTypeRef mainRef = NULL;
				if (AXUIElementCopyAttributeValue(target, kAXMainAttribute, &mainRef) == kAXErrorSuccess && mainRef) {
					isMain = CFBooleanGetValue((CFBooleanRef)mainRef);
					CFRelease(mainRef);
				}
				// 已经是主窗口时交给系统做激活过渡，别再硬抬一次
				if (!isMain) {
					AXUIElementPerformAction(target, kAXRaiseAction);
					AXUIElementSetAttributeValue(target, kAXMainAttribute, kCFBooleanTrue);
				}
				rc = 0;
			}
		}
		CFRelease(appRef);
	}
	// 只有应用没有可枚举窗口时，置前台已经足够
	if (rc != 0 && index < 0) rc = 0;
	return rc;
}

static char pdCapErr[512] = "";
static void pdSetCapErr(NSString *msg) {
	const char *u = msg ? [msg UTF8String] : "";
	if (u) snprintf(pdCapErr, sizeof(pdCapErr), "%s", u);
}
static char* pdGetCapErr(void) { return strdup(pdCapErr); }

typedef CGImageRef (*pdDisplayImageFn)(CGDirectDisplayID);
// pdLegacyDisplayImage：通过运行时符号调用 CoreGraphics 旧抓屏接口作为 ScreenCaptureKit 的兜底
static CGImageRef pdLegacyDisplayImage(CGDirectDisplayID did) {
	static pdDisplayImageFn fn = NULL;
	static int resolved = 0;
	if (!resolved) {
		resolved = 1;
		void *h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL);
		fn = (pdDisplayImageFn)dlsym(h ? h : RTLD_DEFAULT, "CGDisplayCreateImage");
		if (!fn) fn = (pdDisplayImageFn)dlsym(RTLD_DEFAULT, "CGDisplayCreateImage");
	}
	if (!fn) return NULL;
	return fn(did);
}

static int pdEncodeJPEG(CGImageRef img, int maxEdge, int qualityPct, void **outPtr, int *outLen, int *logW, int *logH, int *imgW, int *imgH) {
	if (!img) return 1;
	int pw = (int)CGImageGetWidth(img);
	int ph = (int)CGImageGetHeight(img);
	if (pw <= 0 || ph <= 0) return 1;
	CGDirectDisplayID did = CGMainDisplayID();
	CGRect b = CGDisplayBounds(did);
	int lw = b.size.width > 0 ? (int)llround(b.size.width) : pw;
	int lh = b.size.height > 0 ? (int)llround(b.size.height) : ph;
	int edge = maxEdge > 0 ? maxEdge : 1280;
	double scale = 1.0;
	int maxSide = pw > ph ? pw : ph;
	if (maxSide > edge) scale = (double)edge / (double)maxSide;
	int rw = (int)llround(lw * scale);
	int rh = (int)llround(lh * scale);
	if (rw < 1) rw = 1;
	if (rh < 1) rh = 1;
	int ipw = (int)llround(pw * scale);
	int iph = (int)llround(ph * scale);
	if (ipw < 1) ipw = 1;
	if (iph < 1) iph = 1;
	CGImageRef scaled = NULL;
	if (ipw != pw || iph != ph) {
		CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
		CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)ipw, (size_t)iph, 8, 0, cs, kCGImageAlphaPremultipliedLast);
		if (cs) CGColorSpaceRelease(cs);
		if (ctx) {
			CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
			CGContextDrawImage(ctx, CGRectMake(0, 0, ipw, iph), img);
			scaled = CGBitmapContextCreateImage(ctx);
			CGContextRelease(ctx);
		}
	}
	CGImageRef use = scaled ? scaled : img;
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:use];
	NSData *jpegData = nil;
	if (rep) {
		double q = (qualityPct > 10 && qualityPct <= 100) ? ((double)qualityPct / 100.0) : 0.68;
		jpegData = [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor: @(q)}];
	}
	if (scaled) CGImageRelease(scaled);
	if (!jpegData || jpegData.length == 0) return 1;
	void *buf = malloc((size_t)jpegData.length);
	if (!buf) return 2;
	memcpy(buf, jpegData.bytes, (size_t)jpegData.length);
	*outPtr = buf;
	*outLen = (int)jpegData.length;
	*logW = lw;
	*logH = lh;
	*imgW = ipw;
	*imgH = iph;
	return 0;
}

static int pdCaptureDisplayJPEG(uint32_t displayId, int maxEdge, int qualityPct, void **outPtr, int *outLen, int *logW, int *logH, int *imgW, int *imgH) {
	pdEnsureNoDock();
	if (@available(macOS 14.0, *)) {
		__block NSData *jpegData = nil;
		__block int rw = 0, rh = 0, lw = 0, lh = 0;
		dispatch_semaphore_t done = dispatch_semaphore_create(0);
		[SCShareableContent getShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *err) {
			if (err || !content) { pdSetCapErr([NSString stringWithFormat:@"SCK content: %@", err ? err.localizedDescription : @"nil content"]); dispatch_semaphore_signal(done); return; }
			SCDisplay *picked = nil;
			for (SCDisplay *d in content.displays) {
				if (displayId != 0 && d.displayID == displayId) { picked = d; break; }
				if (displayId == 0 && d.displayID == CGMainDisplayID()) { picked = d; break; }
			}
			if (!picked) picked = content.displays.firstObject;
			if (!picked) { dispatch_semaphore_signal(done); return; }
			lw = (int)picked.width;
			lh = (int)picked.height;
			int edge = maxEdge > 0 ? maxEdge : 1280;
			double scale = 1.0;
			int maxSide = lw > lh ? lw : lh;
			if (maxSide > edge) scale = (double)edge / (double)maxSide;
			rw = (int)llround(lw * scale);
			rh = (int)llround(lh * scale);
			if (rw < 1) rw = 1;
			if (rh < 1) rh = 1;

			SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:picked excludingWindows:@[]];
			SCStreamConfiguration *cfg = [SCStreamConfiguration new];
			cfg.width = (size_t)rw;
			cfg.height = (size_t)rh;
			cfg.showsCursor = YES;
			[SCScreenshotManager captureImageWithFilter:filter configuration:cfg completionHandler:^(CGImageRef img, NSError *e) {
				if (e) { pdSetCapErr([NSString stringWithFormat:@"SCK shot: %@", e.localizedDescription]); }
				if (img) {
					NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
					double q = (qualityPct > 10 && qualityPct <= 100) ? ((double)qualityPct / 100.0) : 0.68;
					jpegData = [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor: @(q)}];
				}
				dispatch_semaphore_signal(done);
			}];
		}];
		int waited = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC));
		if (waited != 0) { pdSetCapErr(@"SCK timeout"); }
		if (waited == 0 && jpegData && jpegData.length > 0) {
			void *buf = malloc((size_t)jpegData.length);
			if (!buf) return 2;
			memcpy(buf, jpegData.bytes, (size_t)jpegData.length);
			*outPtr = buf;
			*outLen = (int)jpegData.length;
			*logW = lw;
			*logH = lh;
			*imgW = rw;
			*imgH = rh;
			return 0;
		}
	}
	// 兜底：ScreenCaptureKit 超时或失败时尝试 CoreGraphics 抓屏，避免远程控制无法显示画面
	CGDirectDisplayID did = displayId != 0 ? displayId : CGMainDisplayID();
	CGImageRef img = pdLegacyDisplayImage(did);
	if (!img && did != CGMainDisplayID()) img = pdLegacyDisplayImage(CGMainDisplayID());
	if (img) {
		int rc = pdEncodeJPEG(img, maxEdge, qualityPct, outPtr, outLen, logW, logH, imgW, imgH);
		CGImageRelease(img);
		return rc;
	}
	return 1;
}
*/
import "C"

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"
	"unsafe"
)

type darwinDriver struct{}

func newDriver() Driver { return darwinDriver{} }

func (darwinDriver) Capabilities() Capabilities {
	raw := C.pdStatusJSON()
	defer C.free(unsafe.Pointer(raw))
	var st struct {
		Accessibility bool `json:"accessibility"`
		Screen        bool `json:"screen"`
		SecureInput   bool `json:"secureInput"`
		Locked        bool `json:"locked"`
	}
	_ = json.Unmarshal([]byte(C.GoString(raw)), &st)
	return Capabilities{
		Platform:             "darwin",
		Supported:            true,
		Mouse:                st.Accessibility,
		Keyboard:             st.Accessibility && !st.SecureInput,
		Window:               st.Accessibility,
		Screen:               st.Screen,
		AccessibilityGranted: st.Accessibility,
		ScreenGranted:        st.Screen,
		SecureInput:          st.SecureInput,
		ScreenLocked:         st.Locked,
	}
}

func (darwinDriver) Displays() ([]Display, error) {
	raw := C.pdDisplaysJSON()
	defer C.free(unsafe.Pointer(raw))
	var list []Display
	if err := json.Unmarshal([]byte(C.GoString(raw)), &list); err != nil {
		return nil, err
	}
	return list, nil
}

func (darwinDriver) CursorPos() (int, int, error) {
	var x, y C.double
	C.pdCursorPos(&x, &y)
	return int(x), int(y), nil
}

func (darwinDriver) MoveMouse(x, y int) error {
	C.pdMoveMouse(C.double(x), C.double(y))
	return nil
}

func (darwinDriver) MouseButton(button string, down bool) error {
	btn := 0
	switch strings.ToLower(button) {
	case "right":
		btn = 1
	case "middle":
		btn = 2
	}
	d := 0
	if down {
		d = 1
	}
	C.pdMouseButton(C.int(btn), C.int(d))
	return nil
}

func (darwinDriver) Scroll(dx, dy int) error {
	C.pdScroll(C.int(dx), C.int(dy))
	return nil
}

func (darwinDriver) KeyEvent(key string, down bool, mods []string) error {
	code, ok := darwinKeyCode(key)
	if !ok {
		return fmt.Errorf("不支持的按键：%s", key)
	}
	flags := darwinModFlags(mods)
	// 若按键本身是修饰键且按下，同步带上自身修饰标志
	if down {
		flags |= darwinModFlags([]string{key})
	}
	d := 0
	if down {
		d = 1
	}
	C.pdKeyEvent(C.uint16_t(code), C.int(d), C.uint64_t(flags))
	return nil
}

func (darwinDriver) ClearModifiers() error {
	C.pdClearModifiers()
	return nil
}

func (darwinDriver) TypeUnicode(text string) error {
	u16 := utf16.Encode([]rune(text))
	if len(u16) == 0 {
		return nil
	}
	C.pdTypeUTF16((*C.UniChar)(unsafe.Pointer(&u16[0])), C.int(len(u16)))
	return nil
}

func (darwinDriver) PasteText(text string) error {
	cStr := C.CString(text)
	defer C.free(unsafe.Pointer(cStr))
	C.pdPasteUTF8(cStr)
	return nil
}

func (darwinDriver) SetClipboardFiles(paths []string) error {
	cStr := C.CString(strings.Join(paths, "\x1e"))
	defer C.free(unsafe.Pointer(cStr))
	C.pdSetClipboardFiles(cStr)
	return nil
}

func (darwinDriver) Windows() ([]WindowInfo, error) {
	raw := C.pdWindowsJSON()
	defer C.free(unsafe.Pointer(raw))
	var list []WindowInfo
	if err := json.Unmarshal([]byte(C.GoString(raw)), &list); err != nil {
		return nil, err
	}
	return list, nil
}

func (d darwinDriver) FocusWindow(id string) error {
	parts := strings.SplitN(id, ":", 2)
	pid, err := strconv.Atoi(parts[0])
	if err != nil || pid <= 0 {
		return fmt.Errorf("无效窗口编号：%s", id)
	}
	index := int64(-1)
	if len(parts) == 2 {
		index, _ = strconv.ParseInt(parts[1], 10, 64)
	}
	// 编号里带序号时直接按序号取窗口，省掉一次全量枚举
	title := ""
	var cTitle *C.char
	if title != "" {
		cTitle = C.CString(title)
		defer C.free(unsafe.Pointer(cTitle))
	}
	if C.pdFocusWindow(C.int(pid), C.long(index), cTitle) != 0 {
		return fmt.Errorf("未找到目标窗口")
	}
	return nil
}

func (d darwinDriver) CaptureDisplay(displayID string, maxEdge int, quality int) (*ScreenFrame, error) {
	var did uint64
	if displayID != "" {
		did, _ = strconv.ParseUint(displayID, 10, 32)
	}
	var ptr unsafe.Pointer
	var outLen, lw, lh, iw, ih C.int
	var rc C.int
	msg := ""
	for attempt := 0; attempt < 2; attempt++ {
		ptr = nil
		outLen, lw, lh, iw, ih = 0, 0, 0, 0, 0
		rc = C.pdCaptureDisplayJPEG(C.uint32_t(did), C.int(maxEdge), C.int(quality), &ptr, &outLen, &lw, &lh, &iw, &ih)
		if rc == 0 && ptr != nil && outLen > 0 {
			break
		}
		if raw := C.pdGetCapErr(); raw != nil {
			msg = C.GoString(raw)
			C.free(unsafe.Pointer(raw))
		}
		if attempt == 0 {
			time.Sleep(120 * time.Millisecond)
		}
	}
	if rc != 0 || ptr == nil || outLen <= 0 {
		if msg != "" {
			return nil, fmt.Errorf("%w（%s）", ErrNoPermission, msg)
		}
		return nil, ErrNoPermission
	}
	defer C.free(ptr)
	data := C.GoBytes(ptr, outLen)
	if displayID == "" {
		if displays, err := d.Displays(); err == nil && len(displays) > 0 {
			displayID = displays[0].ID
			for _, disp := range displays {
				if disp.Primary {
					displayID = disp.ID
					break
				}
			}
		}
	}
	return &ScreenFrame{
		DisplayID:   displayID,
		Width:       int(lw),
		Height:      int(lh),
		ImageWidth:  int(iw),
		ImageHeight: int(ih),
		Format:      "jpeg",
		Data:        data,
	}, nil
}

func (darwinDriver) RequestPermissions(kind string) error {
	switch kind {
	case "accessibility":
		C.pdRequestPermission(1)
	case "screen":
		C.pdRequestPermission(2)
	default:
		C.pdRequestPermission(1)
		C.pdRequestPermission(2)
	}
	return nil
}

func darwinModFlags(mods []string) uint64 {
	var f uint64
	for _, m := range mods {
		switch normKey(m) {
		case "cmd":
			f |= uint64(C.kCGEventFlagMaskCommand)
		case "ctrl":
			f |= uint64(C.kCGEventFlagMaskControl)
		case "alt":
			f |= uint64(C.kCGEventFlagMaskAlternate)
		case "shift":
			f |= uint64(C.kCGEventFlagMaskShift)
		case "fn":
			f |= uint64(C.kCGEventFlagMaskSecondaryFn)
		}
	}
	return f
}

func darwinKeyCode(k string) (uint16, bool) {
	table := map[string]uint16{
		"a": uint16(C.kVK_ANSI_A), "b": uint16(C.kVK_ANSI_B), "c": uint16(C.kVK_ANSI_C), "d": uint16(C.kVK_ANSI_D),
		"e": uint16(C.kVK_ANSI_E), "f": uint16(C.kVK_ANSI_F), "g": uint16(C.kVK_ANSI_G), "h": uint16(C.kVK_ANSI_H),
		"i": uint16(C.kVK_ANSI_I), "j": uint16(C.kVK_ANSI_J), "k": uint16(C.kVK_ANSI_K), "l": uint16(C.kVK_ANSI_L),
		"m": uint16(C.kVK_ANSI_M), "n": uint16(C.kVK_ANSI_N), "o": uint16(C.kVK_ANSI_O), "p": uint16(C.kVK_ANSI_P),
		"q": uint16(C.kVK_ANSI_Q), "r": uint16(C.kVK_ANSI_R), "s": uint16(C.kVK_ANSI_S), "t": uint16(C.kVK_ANSI_T),
		"u": uint16(C.kVK_ANSI_U), "v": uint16(C.kVK_ANSI_V), "w": uint16(C.kVK_ANSI_W), "x": uint16(C.kVK_ANSI_X),
		"y": uint16(C.kVK_ANSI_Y), "z": uint16(C.kVK_ANSI_Z),
		"0": uint16(C.kVK_ANSI_0), "1": uint16(C.kVK_ANSI_1), "2": uint16(C.kVK_ANSI_2), "3": uint16(C.kVK_ANSI_3),
		"4": uint16(C.kVK_ANSI_4), "5": uint16(C.kVK_ANSI_5), "6": uint16(C.kVK_ANSI_6), "7": uint16(C.kVK_ANSI_7),
		"8": uint16(C.kVK_ANSI_8), "9": uint16(C.kVK_ANSI_9),
		"-": uint16(C.kVK_ANSI_Minus), "=": uint16(C.kVK_ANSI_Equal), "[": uint16(C.kVK_ANSI_LeftBracket),
		"]": uint16(C.kVK_ANSI_RightBracket), "\\": uint16(C.kVK_ANSI_Backslash), ";": uint16(C.kVK_ANSI_Semicolon),
		"'": uint16(C.kVK_ANSI_Quote), ",": uint16(C.kVK_ANSI_Comma), ".": uint16(C.kVK_ANSI_Period),
		"/": uint16(C.kVK_ANSI_Slash), "`": uint16(C.kVK_ANSI_Grave),
		"enter": uint16(C.kVK_Return), "tab": uint16(C.kVK_Tab), "space": uint16(C.kVK_Space),
		"backspace": uint16(C.kVK_Delete), "esc": uint16(C.kVK_Escape), "delete": uint16(C.kVK_ForwardDelete),
		"left": uint16(C.kVK_LeftArrow), "right": uint16(C.kVK_RightArrow), "up": uint16(C.kVK_UpArrow), "down": uint16(C.kVK_DownArrow),
		"home": uint16(C.kVK_Home), "end": uint16(C.kVK_End), "pageup": uint16(C.kVK_PageUp), "pagedown": uint16(C.kVK_PageDown),
		"f1": uint16(C.kVK_F1), "f2": uint16(C.kVK_F2), "f3": uint16(C.kVK_F3), "f4": uint16(C.kVK_F4),
		"f5": uint16(C.kVK_F5), "f6": uint16(C.kVK_F6), "f7": uint16(C.kVK_F7), "f8": uint16(C.kVK_F8),
		"f9": uint16(C.kVK_F9), "f10": uint16(C.kVK_F10), "f11": uint16(C.kVK_F11), "f12": uint16(C.kVK_F12),
		"cmd": uint16(C.kVK_Command), "ctrl": uint16(C.kVK_Control), "alt": uint16(C.kVK_Option), "shift": uint16(C.kVK_Shift),
	}
	v, ok := table[normKey(k)]
	return v, ok
}
