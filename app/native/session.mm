#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import "Glasses.h"
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include "microphone.h"
using namespace godot;

class GlassesSession : public RefCounted {
    GDCLASS(GlassesSession,RefCounted)
    FriscoGlasses *tracker = nil;
    FriscoSceneReader *camera = nil;
    Ref<ImageTexture> texture, preview_texture;
    int width = 0, height = 0;
protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("open","size","model","palette"),&GlassesSession::open);
        ClassDB::bind_method(D_METHOD("poll"),&GlassesSession::poll);
        ClassDB::bind_method(D_METHOD("open_scene","explicit_request"),&GlassesSession::open_scene);
        ClassDB::bind_method(D_METHOD("poll_scene"),&GlassesSession::poll_scene);
        ClassDB::bind_method(D_METHOD("start_preview","standalone"),&GlassesSession::start_preview);
        ClassDB::bind_method(D_METHOD("preview"),&GlassesSession::preview);
        ClassDB::bind_method(D_METHOD("end_preview"),&GlassesSession::end_preview);
        ClassDB::bind_method(D_METHOD("start_demo"),&GlassesSession::start_demo);
        ClassDB::bind_method(D_METHOD("mark_demo","opening"),&GlassesSession::mark_demo);
        ClassDB::bind_method(D_METHOD("stop_demo"),&GlassesSession::stop_demo);
        ClassDB::bind_method(D_METHOD("space"),&GlassesSession::space);
        ClassDB::bind_method(D_METHOD("recenter"),&GlassesSession::recenter);
        ClassDB::bind_method(D_METHOD("cancel"),&GlassesSession::cancel);
        ClassDB::bind_method(D_METHOD("restore"),&GlassesSession::restore);
        ClassDB::bind_method(D_METHOD("close"),&GlassesSession::close);
    }
public:
    ~GlassesSession() { close(); }
    void open(Vector2i size, String model, Dictionary palette) {
        close();
        width = size.x;
        height = size.y;
        if (width <= 0 || height <= 0 || int64_t(width)*height > 40000000) return;
        NSMutableDictionary *colors = [NSMutableDictionary dictionary];
        Array roles = palette.keys();
        for (int i = 0; i < roles.size(); ++i) {
            String role = roles[i];
            Color c = palette[role];
            colors[[NSString stringWithUTF8String:role.utf8().get_data()]] =
                [NSColor colorWithSRGBRed:c.r green:c.g blue:c.b alpha:c.a];
        }
        tracker = [[FriscoGlasses alloc] initWithWidth:width height:height
                    model:[NSString stringWithUTF8String:model.utf8().get_data()] palette:colors];
    }
    void open_scene(bool explicit_request) {
        close();
        camera = [FriscoSceneReader new];
        [camera open:explicit_request];
    }
    Dictionary poll_scene() {
        @autoreleasepool {
            Dictionary packet;
            FriscoSceneReader *reader = tracker ? tracker.scene : camera;
            NSData *data = [reader take];
            if (reader.error.length) packet["error"] = String::utf8(reader.error.UTF8String);
            if (data.length) {
                PackedByteArray bytes;
                if (bytes.resize(data.length) == OK) {
                    [data getBytes:bytes.ptrw() length:data.length];
                    packet["jpeg"] = bytes;
                    packet["time"] = reader.time;
                }
            }
            return packet;
        }
    }
    void start_preview(bool standalone) { [tracker startPreview:standalone]; }
    void end_preview() {
        [tracker endPreview];
        preview_texture.unref();
    }
    Dictionary preview() {
        @autoreleasepool {
            Dictionary result;
            PackedByteArray bytes;
            if (!tracker || bytes.resize(960*480*4) != OK) {
                result["status"] = "Cannot start camera preview.";
                return result;
            }
            NSString *status = [tracker preview:bytes.ptrw()];
            result["status"] = String::utf8(status.UTF8String);
            auto image = Image::create_from_data(960,480,false,Image::FORMAT_RGBA8,bytes);
            if (preview_texture.is_null()) preview_texture = ImageTexture::create_from_image(image);
            else preview_texture->update(image);
            result["texture"] = preview_texture;
            return result;
        }
    }
    String start_demo() {
        if (!tracker) return "Glasses are unavailable.";
        return String::utf8([tracker startDemo].UTF8String);
    }
    void mark_demo(bool opening) { [tracker markDemo:opening]; }
    String stop_demo() { return tracker ? String::utf8([tracker stopDemo].UTF8String) : String(); }
    void space() { [tracker space]; }
    void recenter() { [tracker recenter]; }
    void cancel() { [tracker cancel]; }
    void restore() { [tracker restore]; }
    void close() {
        [camera close];
        camera = nil;
        [tracker close];
        tracker = nil;
        preview_texture.unref();
        texture.unref();
    }
    Dictionary poll() {
        @autoreleasepool {
            Dictionary result;
            if (!tracker) {
                result["error"] = "Unable to start tracking at this window size.";
                return result;
            }
            [tracker poll];
            if (tracker.demoFailed) result["demo_failed"] = true;
            if (tracker.error.length) {
                result["error"] = String::utf8(tracker.error.UTF8String);
                return result;
            }
            result["stage"] = String::utf8(tracker.stage.UTF8String);
            if (tracker.needsScreenHint) result["screen_lost"] = true;
            if (tracker.recovery.length) result["recovery"] = String::utf8(tracker.recovery.UTF8String);
            if ([tracker.stage isEqualToString:@"tracking"]) texture.unref();
            result["status"] = String::utf8(tracker.status.UTF8String);
            result["index"] = int64_t(tracker.index);
            result["ready"] = bool(tracker.ready);
            result["holding"] = bool(tracker.holding);
            result["valid"] = bool(tracker.valid);
            if (tracker.valid && tracker.fresh)
                result["xy"] = Vector2(tracker.point.x,tracker.point.y);
            if (tracker.needsDraw) {
                PackedByteArray bytes;
                if (bytes.resize(int64_t(width)*height*4) != OK) {
                    result["error"] = "Insufficient memory for calibration.";
                    return result;
                }
                [tracker draw:bytes.ptrw()];
                auto image = Image::create_from_data(width,height,false,Image::FORMAT_RGBA8,bytes);
                if (texture.is_null()) texture = ImageTexture::create_from_image(image);
                else texture->update(image);
                result["texture"] = texture;
            }
            return result;
        }
    }
};

class FriscoMicrophone : public RefCounted {
    GDCLASS(FriscoMicrophone,RefCounted)
    FriscoAudioInput *input = nil;
protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("open"),&FriscoMicrophone::open);
        ClassDB::bind_method(D_METHOD("poll"),&FriscoMicrophone::poll);
        ClassDB::bind_method(D_METHOD("close"),&FriscoMicrophone::close);
    }
public:
    ~FriscoMicrophone() { close(); }
    void open() {
        close();
        input = [FriscoAudioInput new];
        [input open];
    }
    void close() {
        [input close];
        input = nil;
    }
    Dictionary poll() {
        @autoreleasepool {
            Dictionary event;
            NSString *error = nil;
            NSData *chunk = [input drain:&error];
            if (error) event["error"] = String::utf8(error.UTF8String);
            if (chunk.length) {
                PackedByteArray bytes;
                bytes.resize(chunk.length);
                [chunk getBytes:bytes.ptrw() length:chunk.length];
                event["pcm"] = bytes;
            }
            return event;
        }
    }
};

extern "C" GDExtensionBool GDE_EXPORT frisco_init(GDExtensionInterfaceGetProcAddress proc,
        GDExtensionClassLibraryPtr lib,GDExtensionInitialization* init){
    GDExtensionBinding::InitObject binding(proc,lib,init);
    binding.register_initializer([](ModuleInitializationLevel level){
        if(level==MODULE_INITIALIZATION_LEVEL_SCENE) {
            ClassDB::register_class<GlassesSession>();
            ClassDB::register_class<FriscoMicrophone>();
        }
    });
    binding.register_terminator([](ModuleInitializationLevel){});
    binding.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
    return binding.init();
}
