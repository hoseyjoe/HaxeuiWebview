// look.hdll: what test/window.ps1 tells on Windows, on macOS, and from inside the app, because no other program is
// told an app's views here. Built by test/build-look.sh into build/test; test/Look.hx has its two functions.
// windows: the app's visible windows and the views in them, with class and place, in pixels from the top left of the
// window's content. A web view's container is called "webview_widget", as its window is on Windows.
// pixels: the colours at the points asked for, as the window server shows the window, native views included, wherever
// the window is. A program may take a picture of its own windows without being allowed to record the screen.
#define HL_NAME(n) look_##n
#include <hl.h>
#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#include <dlfcn.h>

// Not in the headers from macOS 15 on, and still there
typedef CGImageRef (*ListImage)(CGRect, uint32_t, uint32_t, uint32_t);

static void one(NSMutableArray* out, NSString* name, BOOL child, BOOL visible, double x, double y, double w, double h)
{
    [out addObject:@{@"class": name, @"child": @(child), @"visible": @(visible),
        @"x": @(lround(x)), @"y": @(lround(y)), @"w": @(lround(w)), @"h": @(lround(h))}];
}

static void views(NSMutableArray* out, NSView* view, NSRect content, double scale)
{
    for (NSView* v in view.subviews)
    {
        BOOL web = [NSStringFromClass([v class]) isEqualToString:@"HxWebHostView"];
        NSRect r = [v convertRect:v.bounds toView:nil];
        one(out, web ? @"webview_widget" : NSStringFromClass([v class]), YES, !v.hiddenOrHasHiddenAncestor,
            (r.origin.x - content.origin.x) * scale, (NSMaxY(content) - NSMaxY(r)) * scale, r.size.width * scale, r.size.height * scale);
        if (!web) views(out, v, content, scale);
    }
}

static NSString* look(NSString* points, NSString* file)
{
    NSMutableArray* windows = [NSMutableArray array];
    NSMutableArray* pixels = [NSMutableArray array];
    BOOL first = YES;
    for (NSWindow* w in [NSApplication sharedApplication].windows)
    {
        if (!w.visible || !w.contentView) continue;
        double scale = w.backingScaleFactor;
        NSRect content = [w.contentView convertRect:w.contentView.bounds toView:nil]; // in the window, from its bottom left
        NSRect frame = w.frame;
        double left = content.origin.x * scale, top = (frame.size.height - NSMaxY(content)) * scale;
        one(windows, NSStringFromClass([w class]), NO, YES, -left, -top, frame.size.width * scale, frame.size.height * scale);
        views(windows, w.contentView, content, scale);
        if (!first || (points.length == 0 && file.length == 0)) continue;
        first = NO;

        ListImage list = (ListImage)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
        // This window only, without its shadow, in the display's own pixels
        CGImageRef image = list ? list(CGRectNull, 1 << 3, (uint32_t)w.windowNumber, (1 << 0) | (1 << 3)) : NULL;
        if (!image) return @"{\"error\":\"no picture of the window\"}";
        size_t iw = CGImageGetWidth(image), ih = CGImageGetHeight(image);
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        uint8_t* data = calloc(iw * ih, 4);
        CGContextRef ctx = CGBitmapContextCreate(data, iw, ih, 8, iw * 4, srgb, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGContextDrawImage(ctx, CGRectMake(0, 0, iw, ih), image);
        // The picture is as many pixels as the window has, whatever the display's scale is
        double sx = iw / (frame.size.width * scale), sy = ih / (frame.size.height * scale);
        for (NSString* q in [points componentsSeparatedByString:@";"])
        {
            if (q.length == 0) continue;
            NSArray* at = [q componentsSeparatedByString:@","];
            long px = lround(([at[0] doubleValue] + left) * sx), py = lround(([at[1] doubleValue] + top) * sy);
            if (px < 0 || py < 0 || px >= (long)iw || py >= (long)ih) { [pixels addObject:@"outside"]; continue; }
            uint8_t* c = data + (py * iw + px) * 4;
            [pixels addObject:[NSString stringWithFormat:@"#%02x%02x%02x", c[0], c[1], c[2]]];
        }
        if (file.length)
        {
            CGImageDestinationRef to = CGImageDestinationCreateWithURL((CFURLRef)[NSURL fileURLWithPath:file], CFSTR("public.png"), 1, NULL);
            if (to) { CGImageDestinationAddImage(to, image, NULL); CGImageDestinationFinalize(to); CFRelease(to); }
        }
        CGContextRelease(ctx);
        CGColorSpaceRelease(srgb);
        free(data);
        CGImageRelease(image);
    }
    NSData* json = [NSJSONSerialization dataWithJSONObject:@{@"windows": windows, @"pixels": pixels} options:0 error:nil];
    return [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease];
}

// One line of JSON, as window.ps1 answers: {"windows":[...],"pixels":[...]}. `points` is "x,y;x,y..." and `file`
// a PNG to write, or nothing: both UTF-8.
HL_PRIM vbyte* HL_NAME(at)(vbyte* points, vbyte* file)
{
    @autoreleasepool
    {
        const char* text = look([NSString stringWithUTF8String:(char*)points], [NSString stringWithUTF8String:(char*)file]).UTF8String;
        size_t n = strlen(text) + 1;
        vbyte* out = hl_gc_alloc_noptr((int)n);
        memcpy(out, text, n);
        return out;
    }
}
DEFINE_PRIM(_BYTES, at, _BYTES _BYTES);

// Whether `window` is one of this app's own windows.
HL_PRIM bool HL_NAME(owns)(void* window)
{
    for (NSWindow* w in [NSApplication sharedApplication].windows) if ((void*)w == window) return true;
    return false;
}
DEFINE_PRIM(_BOOL, owns, _ABSTRACT(webview));
