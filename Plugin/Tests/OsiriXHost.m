//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// A standalone host for the actual bundle. The OsiriX SDK has declarations
// only, so this process supplies the subset needed for a synthetic 2D viewer.
#import <Cocoa/Cocoa.h>

NSString *const OsirixViewerWillChangeNotification = @"viewerWillChange";
NSString *const OsirixDCMViewIndexChangedNotification = @"indexChanged";
NSString *const OsirixAddROINotification = @"addROI";
NSString *const OsirixROIChangeNotification = @"roiChange";

@interface PluginFilter : NSObject
- (void)initPlugin;
- (long)filterImage:(NSString *)menu;
- (BOOL)isCertifiedForMedicalImaging;
- (void)willUnload;
@end
@implementation PluginFilter
- (void)initPlugin {}
- (long)filterImage:(NSString *)menu { return -1; }
- (BOOL)isCertifiedForMedicalImaging { return YES; }
- (void)willUnload {}
@end

@interface DCMPix : NSObject
@property long pwidth, pheight, frameNo;
@property BOOL isRGB, isOriginDefined, notAbleToLoadImage;
@property double originX, originY, originZ, pixelSpacingX, pixelSpacingY;
@property (copy) NSString *studyInstanceUID, *seriesInstanceUID, *SOPInstanceUID;
@property (strong) NSMutableData *pixels;
@end
@implementation DCMPix
- (void)CheckLoad {}
- (float *)fImage { return self.pixels.mutableBytes; }
- (void)orientationDouble:(double *)o { o[0] = o[4] = o[8] = 1; }
+ (NSPoint)originCorrectedAccordingToOrientation:(DCMPix *)p { return NSMakePoint(p.originX, p.originY); }
@end

@interface DCMView : NSView
@property short curImage;
@property (strong) DCMPix *curDCM;
@property float curWL, curWW;
@end
@implementation DCMView
// Transpose the axes so an unconverted mouse location misses the disk.
- (NSPoint)ConvertFromNSView2GL:(NSPoint)p { return NSMakePoint(p.y, p.x); }
- (NSPoint)ConvertFromGL2NSView:(NSPoint)p { return NSMakePoint(p.y, p.x); }
@end

@interface ROI : NSObject
@property (strong) DCMPix *pix;
@property (weak) DCMView *curView;
@property (strong) NSData *texture;
@property (copy) NSString *name;
@property NSTimeInterval groupID;
@property int x, y, w, h;
@end
@implementation ROI
- (instancetype)initWithTexture:(unsigned char *)p textWidth:(int)w textHeight:(int)h textName:(NSString *)name
                      positionX:(int)x positionY:(int)y spacingX:(float)dx spacingY:(float)dy imageOrigin:(NSPoint)o {
    if ((self = [super init])) {
        assert(name.length && dx == 0.5 && dy == 1 && o.x == 12);
        _x = x; _y = y; _w = w; _h = h;
        _name = [name copy];
        _texture = [NSData dataWithBytes:p length:w*h];
    }
    return self;
}
@end

@interface ViewerController : NSWindowController <NSToolbarDelegate>
@property (strong) NSToolbar *toolbar;
@property (strong) NSBundle *plugin;
@property (strong) DCMView *imageView;
@property (strong) NSMutableArray *pixList, *roiList;
@property short curMovieIndex;
@property int undoCount, refreshCount;
@end
static ViewerController *viewer;
@implementation ViewerController
+ (ViewerController *)frontMostDisplayed2DViewer { return viewer; }
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar { return @[@"Tools", @"WLWW"]; }
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    NSArray *items = [self toolbarDefaultItemIdentifiers:toolbar];
    if (![self.plugin.infoDictionary[@"allowToolbarIcon"] boolValue]) return items;
    return [items arrayByAddingObjectsFromArray:self.plugin.infoDictionary[@"ToolbarNames"]];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
 willBeInsertedIntoToolbar:(BOOL)insert {
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    item.label = item.paletteLabel = identifier;
    if ([self.plugin.infoDictionary[@"MenuTitles"] containsObject:identifier]) {
        item.image = [self.plugin imageForResource:self.plugin.infoDictionary[@"ToolbarIcon"]];
    }
    return item;
}
- (BOOL)windowWillClose { return NO; }
- (void)addToUndoQueue:(NSString *)kind { assert([kind isEqual:@"roi"]); self.undoCount++; }
- (void)needsDisplayUpdate { self.refreshCount++; }
@end

static void selectSlice(int i) {
    viewer.imageView.curDCM = viewer.pixList[i];
    viewer.imageView.curImage = i;
    [NSNotificationCenter.defaultCenter postNotificationName:OsirixDCMViewIndexChangedNotification object:viewer.imageView];
}

static void createViewer(void) {
    NSRect frame = NSMakeRect(-8000, -8000, 512, 512);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    viewer = [[ViewerController alloc] initWithWindow:window];
    viewer.imageView = [[DCMView alloc] initWithFrame:NSMakeRect(0, 0, 512, 512)];
    viewer.imageView.curWL = 0.5;
    viewer.imageView.curWW = 1;
    [window.contentView addSubview:viewer.imageView];
    viewer.pixList = [NSMutableArray array];
    viewer.roiList = [NSMutableArray array];
    for (int i = 0; i < 3; ++i) {
        DCMPix *pix = [DCMPix new];
        pix.studyInstanceUID = @"synthetic";
        pix.seriesInstanceUID = @"stack";
        pix.SOPInstanceUID = [NSString stringWithFormat:@"slice-%d", i];
        pix.pwidth = pix.pheight = 512;
        pix.pixelSpacingX = 0.5;
        pix.pixelSpacingY = 1;
        pix.isOriginDefined = YES;
        pix.originX = 12;
        pix.originZ = 3*i;
        pix.pixels = [NSMutableData dataWithLength:512*512*sizeof(float)];
        for (int y = 0; y < 512; ++y) {
            for (int x = 0; x < 512; ++x) {
                pix.fImage[y*512+x] = (x-210)*(x-210)+(y-283)*(y-283) < 49*49 ? 0.9f : 0.1f;
            }
        }
        [viewer.pixList addObject:pix];
        [viewer.roiList addObject:[NSMutableArray array]];
    }
    selectSlice(1);
    [window orderFront:nil];
}

static void checkToolbar(NSBundle *bundle, PluginFilter *filter) {
    viewer.plugin = bundle;
    NSToolbar *bar = [[NSToolbar alloc] initWithIdentifier:@"AnySegTest"];
    viewer.toolbar = bar;
    bar.delegate = viewer;
    bar.allowsUserCustomization = YES;
    bar.autosavesConfiguration = NO;
    NSWindow *panel = [[NSWindow alloc] initWithContentRect:NSMakeRect(-8000, -8000, 640, 100)
                                                 styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    panel.releasedWhenClosed = NO;
    panel.toolbar = bar;
    NSArray *original = @[@"Tools", @"WLWW"];
    NSArray *expected = @[@"Tools", @"AnySeg", @"WLWW"];
    assert([[bar.items valueForKey:@"itemIdentifier"] isEqual:original]);
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:viewer.window];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    assert([[bar.items valueForKey:@"itemIdentifier"] isEqual:expected]);
    assert(bar.items[1].image.isValid);
    [filter initPlugin];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    assert([[bar.items valueForKey:@"itemIdentifier"] isEqual:expected]);
    [bar removeItemAtIndex:1];
    [filter initPlugin];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    assert([[bar.items valueForKey:@"itemIdentifier"] isEqual:original]);
    [panel close];
    puts("PASS: AnySeg toolbar icon, placement, no duplicates and manual removal");
}

static NSButton *findButton(NSView *root, SEL action) {
    if ([root isKindOfClass:NSButton.class] && [(NSButton *)root action] == action) return (NSButton *)root;
    for (NSView *subview in root.subviews) {
        NSButton *button = findButton(subview, action);
        if (button) return button;
    }
    return nil;
}

static NSButton *button(NSString *action) {
    for (NSWindow *window in viewer.window.childWindows) {
        NSButton *button = findButton(window.contentView, NSSelectorFromString(action));
        if (button) return button;
    }
    return nil;
}

static void waitForButton(NSString *action) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:90];
    while (!button(action).enabled && deadline.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
    }
    if (!button(action).enabled) {
        NSLog(@"Timed out waiting for %@", action);
        exit(1);
    }
}

static void click(void) {
    for (NSNumber *type in @[@(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp)]) {
        NSEvent *event = [NSEvent mouseEventWithType:type.integerValue location:NSMakePoint(283, 210)
                                      modifierFlags:0 timestamp:0 windowNumber:viewer.window.windowNumber
                                            context:nil eventNumber:0 clickCount:1 pressure:1];
        [NSApp sendEvent:event];
    }
}

// Render one point of the preview into a bitmap in AppKit coordinates.
// The transpose in DCMView makes the untransformed location a useful control.
static unsigned char previewAlpha(int x, int y) {
    NSView *canvas = nil;
    for (NSWindow *window in viewer.window.childWindows) {
        if (window.ignoresMouseEvents) canvas = window.contentView;
    }
    assert(canvas && NSWidth(canvas.bounds) == 512);
    unsigned char alpha = 0;
    CGContextRef context = CGBitmapContextCreate(&alpha, 1, 1, 8, 1, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    CGContextTranslateCTM(context, 0.5-x, 0.5-y);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:context flipped:NO];
    [canvas drawRect:canvas.bounds];
    [NSGraphicsContext restoreGraphicsState];
    CGContextRelease(context);
    return alpha;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
        assert([bundle.infoDictionary[@"pluginType"] isEqual:@"roiTool"]);
        assert([bundle.infoDictionary[@"MenuTitles"] containsObject:@"AnySeg"]);
        NSError *error = nil;
        if (![bundle loadAndReturnError:&error]) {
            NSLog(@"%@", error);
            return 1;
        }
        assert([bundle.principalClass isSubclassOfClass:PluginFilter.class]);
        PluginFilter *filter = [bundle.principalClass new];
        assert(!filter.isCertifiedForMedicalImaging);
        [filter initPlugin];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        createViewer();
        checkToolbar(bundle, filter);
        // Exercise both choices in the synthetic host only. This process has
        // a temporary home and never writes the real application's settings.
        for (int i = 0; i < 2; ++i) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                [NSApp stopModalWithCode:i ? NSAlertFirstButtonReturn : NSAlertSecondButtonReturn];
            });
            assert([filter filterImage:@"AnySeg"] == 0);
            assert((button(@"stop") != nil) == (i == 1));
        }
        assert(viewer.window.childWindows.count == 2 && !button(@"apply").enabled);
        [button(@"stop") performClick:nil];
        assert(viewer.window.childWindows.count == 0);
        assert([filter filterImage:@"AnySeg"] == 0);
        [NSNotificationCenter.defaultCenter postNotificationName:OsirixViewerWillChangeNotification object:viewer];
        assert(viewer.window.childWindows.count == 0);
        puts("PASS: bundle loading, consent, cancellation, series replacement");
        if (argc > 2) {
            NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                                 inDomains:NSUserDomainMask].firstObject;
            assert([[support URLByAppendingPathComponent:@"OsiriX/AnySeg/MedSAM2_latest.safetensors"].path
                    isEqualToString:@(argv[2])]);
            assert([filter filterImage:@"AnySeg"] == 0);
            click();
            waitForButton(@"propagate");
            assert(previewAlpha(283, 210) > 0 && previewAlpha(210, 283) == 0);
            selectSlice(0);
            [button(@"apply") performClick:nil];
            assert(viewer.window.childWindows.count == 0 && viewer.undoCount == 0);
            for (int run = 0; run < 2; ++run) {
                selectSlice(1);
                assert([filter filterImage:@"AnySeg"] == 0);
                click();
                waitForButton(@"propagate");
                [button(@"propagate") performClick:nil];
                waitForButton(@"apply");
                assert(viewer.undoCount == 0);
                for (NSArray *list in viewer.roiList) assert(list.count == 0);
                selectSlice(0);
                if (!run) [viewer.pixList[2] fImage][0] += 1;
                [button(@"apply") performClick:nil];
                assert(viewer.window.childWindows.count == 0);
                assert(viewer.undoCount == run);
                for (NSArray *list in viewer.roiList) assert(list.count == run);
            }
            assert(viewer.refreshCount == 1);
            ROI *first = viewer.roiList[0][0];
            assert(first.groupID != 0);
            for (int i = 0; i < 3; ++i) {
                ROI *roi = viewer.roiList[i][0];
                assert(roi.groupID == first.groupID && [roi.name isEqual:first.name]);
                assert(roi.pix == viewer.pixList[i] && roi.curView == viewer.imageView);
                assert(roi.x > 0 && roi.y > 0 && roi.x <= 210 && roi.y <= 283);
                assert(roi.x + roi.w > 210 && roi.y + roi.h > 283);
                assert(((const unsigned char *)roi.texture.bytes)[(283-roi.y)*roi.w+210-roi.x] == 255);
            }
            puts("PASS: point inference, propagation, scrolling, stale pixels, 3 grouped ROIs and one undo record");
            selectSlice(1);
            assert([filter filterImage:@"AnySeg"] == 0);
            click();
            waitForButton(@"apply");
            [button(@"apply") performClick:nil];
            assert(viewer.undoCount == 2 && [viewer.roiList[1] count] == 2);
            ROI *single = viewer.roiList[1][1];
            assert(single.groupID == 0 && ![single.name isEqual:first.name]);
            puts("PASS: separate name for a single-slice insertion");
        }
        assert([filter filterImage:@"AnySeg"] == 0);
        [filter willUnload];
        assert(viewer.window.childWindows.count == 0);
        [viewer.window close];
        puts("PASS: unload");
    }
    return 0;
}
