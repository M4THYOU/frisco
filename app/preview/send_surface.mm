#include "surface_message.h"
#import <IOSurface/IOSurface.h>
#include <servers/bootstrap.h>
#include <node_api.h>
#include <cstring>

struct Destination {
    mach_port_t port = MACH_PORT_NULL;
};

static napi_value connect_port(napi_env env, napi_callback_info info) {
    napi_value arg, result;
    size_t count = 1, length = 0;
    char name[BOOTSTRAP_MAX_NAME_LEN]{};
    napi_get_cb_info(env, info, &count, &arg, nullptr, nullptr);
    mach_port_t port = MACH_PORT_NULL;
    if (count == 1 && napi_get_value_string_utf8(env, arg, name, sizeof(name), &length) == napi_ok &&
            length > 0 && bootstrap_look_up(bootstrap_port, name, &port) == KERN_SUCCESS) {
        auto dest = new Destination{port};
        napi_create_external(env, dest, [](napi_env, void *ptr, void *) {
            auto d = static_cast<Destination *>(ptr);
            mach_port_deallocate(mach_task_self(), d->port);
            delete d;
        }, nullptr, &result);
    } else {
        napi_get_null(env, &result);
    }
    return result;
}

static napi_value send_surface(napi_env env, napi_callback_info info) {
    napi_value args[2], result;
    size_t count = 2, size = 0;
    void *destination = nullptr, *data = nullptr;
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    bool sent = false;
    if (count == 2 && napi_get_value_external(env,args[0],&destination) == napi_ok &&
            napi_get_buffer_info(env,args[1],&data,&size) == napi_ok && size == sizeof(IOSurfaceRef)) {
        IOSurfaceRef surface;
        std::memcpy(&surface, data, sizeof(surface));
        SurfaceMessage m{};
        m.surface.name = IOSurfaceCreateMachPort(surface);
        if (m.surface.name != MACH_PORT_NULL) {
            m.header.msgh_bits = MACH_MSGH_BITS_COMPLEX | MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND,0);
            m.header.msgh_remote_port = static_cast<Destination *>(destination)->port;
            m.header.msgh_size = sizeof(m);
            m.header.msgh_id = kSurfaceMessage;
            m.body.msgh_descriptor_count = 1;
            m.surface.type = MACH_MSG_PORT_DESCRIPTOR;
            m.surface.disposition = MACH_MSG_TYPE_COPY_SEND;
            sent = mach_msg(&m.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT,
                    sizeof(m), 0, MACH_PORT_NULL, 0, MACH_PORT_NULL) == KERN_SUCCESS;
            mach_port_deallocate(mach_task_self(),m.surface.name);
        }
    }
    napi_get_boolean(env, sent, &result);
    return result;
}

NAPI_MODULE_INIT() {
    napi_property_descriptor methods[] = {
        {"connect", nullptr, connect_port, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"send", nullptr, send_surface, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, 2, methods);
    return exports;
}
