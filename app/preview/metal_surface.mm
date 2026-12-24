#include <godot_cpp/godot.hpp>
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#include <servers/bootstrap.h>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include "surface_message.h"

class PreviewSurface : public godot::RefCounted {
    GDCLASS(PreviewSurface, godot::RefCounted)
    mach_port_t port = MACH_PORT_NULL;
    id<MTLCommandQueue> queue = nil;

protected:
    static void _bind_methods() {
        godot::ClassDB::bind_method(godot::D_METHOD("listen", "name", "queue"), &PreviewSurface::listen);
        godot::ClassDB::bind_method(godot::D_METHOD("copy_frame", "destination"), &PreviewSurface::copy_frame);
    }

public:
    bool listen(const godot::String &name, uint64_t queue_handle) {
        if (port || !queue_handle) return false;
        auto task = mach_task_self();
        if (mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &port) != KERN_SUCCESS ||
                mach_port_insert_right(task, port, port, MACH_MSG_TYPE_MAKE_SEND) != KERN_SUCCESS)
            return false;
        auto status = bootstrap_register(bootstrap_port, const_cast<char *>(name.utf8().get_data()), port);
        mach_port_deallocate(task, port);
        if (status != KERN_SUCCESS) return false;
        queue = (__bridge id<MTLCommandQueue>)(void *)queue_handle;
        return true;
    }

    // A zero destination discards an old-size frame, consuming its send right.
    bool copy_frame(uint64_t destination) {
        struct { SurfaceMessage m; mach_msg_max_trailer_t trailer; } packet{};
        auto &m = packet.m;
        if (mach_msg(&m.header,MACH_RCV_MSG | MACH_RCV_TIMEOUT,0,sizeof(packet),
                port,0,MACH_PORT_NULL) != KERN_SUCCESS) return false;
        bool valid = m.header.msgh_id == kSurfaceMessage && m.header.msgh_size == sizeof(m) &&
                (m.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) && m.body.msgh_descriptor_count == 1 &&
                m.surface.type == MACH_MSG_PORT_DESCRIPTOR;
        IOSurfaceRef surface = valid && destination ? IOSurfaceLookupFromMachPort(m.surface.name) : nullptr;
        mach_msg_destroy(&m.header);
        if (!surface) return valid && !destination;
        id<MTLTexture> dst = (__bridge id<MTLTexture>)(void *)destination;
        id<MTLTexture> src = nil;
        if (IOSurfaceGetWidth(surface) == dst.width && IOSurfaceGetHeight(surface) == dst.height &&
                IOSurfaceGetBytesPerElement(surface) == 4) {
            auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:dst.pixelFormat
                    width:dst.width height:dst.height mipmapped:NO];
            desc.storageMode = MTLStorageModeShared;
            src = [queue.device newTextureWithDescriptor:desc iosurface:surface plane:0];
        }
        CFRelease(surface);
        if (!src) return false;
        auto command = [queue commandBuffer];
        auto blit = [command blitCommandEncoder];
        [blit copyFromTexture:src toTexture:dst];
        [blit endEncoding];
        [command commit];
        // Chromium may recycle its IOSurface the moment Godot acknowledges this paint.
        [command waitUntilCompleted];
        return command.status == MTLCommandBufferStatusCompleted;
    }

    ~PreviewSurface() {
        if (port) mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
    }
};

extern "C" GDExtensionBool GDE_EXPORT preview_surface_init(GDExtensionInterfaceGetProcAddress proc,
        GDExtensionClassLibraryPtr lib, GDExtensionInitialization *init) {
    godot::GDExtensionBinding::InitObject binding(proc, lib, init);
    binding.register_initializer([](godot::ModuleInitializationLevel level) {
        if (level == godot::MODULE_INITIALIZATION_LEVEL_SCENE)
            godot::ClassDB::register_class<PreviewSurface>();
    });
    binding.register_terminator([](godot::ModuleInitializationLevel) {});
    binding.set_minimum_library_initialization_level(godot::MODULE_INITIALIZATION_LEVEL_SCENE);
    return binding.init();
}
