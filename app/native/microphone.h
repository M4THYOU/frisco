// macOS input only. The Canvas never needs to open an audio output device.
// Keep all blocking device calls on a serial queue. The renderer just drains
// a bounded buffer of signed mono PCM and can cancel even during startup.
#pragma once
#import <AVFoundation/AVFoundation.h>
#include <atomic>
#include <mutex>

@interface FriscoAudioInput : NSObject <AVCaptureAudioDataOutputSampleBufferDelegate>
- (void)open;
- (void)close;
- (void)consume:(CMSampleBufferRef)sample;
- (NSData *)drain:(NSString * __strong *)error;
+ (NSDictionary *)settings;
@end

@implementation FriscoAudioInput {
    dispatch_queue_t _queue;
    AVCaptureSession *_session;
    std::atomic<bool> _closed;
    std::mutex _lock;
    NSMutableData *_pending;
    NSString *_error;
}
- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("frisco.dictation", DISPATCH_QUEUE_SERIAL);
        _pending = [NSMutableData data];
        _closed = false;
    }
    return self;
}

+ (NSDictionary *)settings {
    return @{AVFormatIDKey:@(kAudioFormatLinearPCM), AVSampleRateKey:@16000,
             AVNumberOfChannelsKey:@1, AVLinearPCMBitDepthKey:@16,
             AVLinearPCMIsFloatKey:@NO, AVLinearPCMIsBigEndianKey:@NO,
             AVLinearPCMIsNonInterleaved:@NO};
}

- (void)fail:(NSString *)reason {
    std::lock_guard guard(_lock);
    _error = reason;
}

- (void)begin:(BOOL)granted {
    if (_closed) return;
    if (!granted) {
        [self fail:@"Enable microphone access for Frisco in System Settings, then start dictation again."];
        return;
    }
    @try {
        AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio];
        AVCaptureDeviceInput *input = device ? [AVCaptureDeviceInput deviceInputWithDevice:device error:nil] : nil;
        AVCaptureSession *session = [AVCaptureSession new];
        if (!input || ![session canAddInput:input]) {
            [self fail:@"No microphone is available. Check your input device and try again."];
            return;
        }
        [session addInput:input];
        AVCaptureAudioDataOutput *output = [AVCaptureAudioDataOutput new];
        output.audioSettings = FriscoAudioInput.settings;
        if (![session canAddOutput:output]) {
            [self fail:@"Couldn’t set up microphone capture."];
            return;
        }
        [session addOutput:output];
        [output setSampleBufferDelegate:self queue:_queue];
        if (_closed) return;
        _session = session;
        [session startRunning];
        if (!session.running) [self fail:@"Couldn’t start the microphone. Check your input device."];
    } @catch (NSException *exception) {
        [self fail:@"The microphone could not provide audio for dictation."];
    }
}

- (void)open {
    dispatch_async(_queue, ^{
        if (self->_closed) return;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
            dispatch_async(self->_queue, ^{ [self begin:granted]; });
        }];
    });
}

- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sample
       fromConnection:(AVCaptureConnection *)connection {
    [self consume:sample];
}

- (void)consume:(CMSampleBufferRef)sample {
    if (_closed || !CMSampleBufferDataIsReady(sample)) return;
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    auto description = CMSampleBufferGetFormatDescription(sample);
    auto format = description ? CMAudioFormatDescriptionGetStreamBasicDescription(description) : nullptr;
    if (!block || !format || format->mFormatID!=kAudioFormatLinearPCM || format->mSampleRate!=16000 ||
            format->mChannelsPerFrame!=1 || format->mBitsPerChannel!=16 || format->mBytesPerFrame!=2 ||
            !(format->mFormatFlags & kAudioFormatFlagIsSignedInteger) ||
            (format->mFormatFlags & kAudioFormatFlagIsBigEndian)) {
        [self fail:@"The microphone returned an unsupported audio format."];
        return;
    }
    size_t count = CMBlockBufferGetDataLength(block);
    if (!count) return;
    std::lock_guard guard(_lock);
    if (_closed || _error) return;
    if (count%2 || count+_pending.length>64000) {
        _error = @"Microphone audio was interrupted. Please try again.";
        return;
    }
    size_t start = _pending.length;
    [_pending increaseLengthBy:count];
    if (CMBlockBufferCopyDataBytes(block,0,count,static_cast<uint8_t *>(_pending.mutableBytes)+start)!=noErr)
        _error = @"Couldn’t read microphone audio.";
}

- (NSData *)drain:(NSString * __strong *)error {
    std::lock_guard guard(_lock);
    *error = _error;
    if (!_pending.length || _closed || _error) return nil;
    NSData *data = _pending;
    _pending = [NSMutableData data];
    return data;
}

- (void)close {
    if (_closed.exchange(true)) return;
    dispatch_async(_queue, ^{
        [self->_session stopRunning];
        self->_session = nil;
    });
}
@end
