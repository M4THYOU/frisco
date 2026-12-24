#pragma once
#include <mach/mach.h>

// Transfer one private IOSurface send right to the preview that requested it.
struct SurfaceMessage {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t surface;
};
constexpr mach_msg_id_t kSurfaceMessage = 0x435350;
