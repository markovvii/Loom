#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import "loom_shader.h"

NS_ASSUME_NONNULL_BEGIN

@class LoomMacDisplay;

@interface LoomSceneStore : NSObject
- (BOOL)keep:(uint64_t)identifier shape:(const double *)shape bytes:(const uint8_t *)bytes length:(size_t)length;
- (void)forget:(uint64_t)identifier;
@end

@interface LoomShaderList : NSObject
@property (nonatomic, readonly) NSInteger width, height;
- (nullable instancetype)initWithWords:(const uint64_t *)words count:(size_t)count bytes:(const uint8_t *)bytes length:(size_t)length;
- (nullable LoomShaderList *)listWithCells:(const LoomGlyphCell *)cells cellCount:(NSInteger)cellCount
                                   indices:(const NSInteger *)indices count:(NSInteger)count NS_SWIFT_NAME(placing(_:cellCount:indices:count:));
@end

@protocol LoomTargetPool
- (nullable id<MTLTexture>)targetWithWidth:(NSInteger)width height:(NSInteger)height device:(id<MTLDevice>)device NS_SWIFT_NAME(target(width:height:device:));
- (void)give:(NSArray<id<MTLTexture>> *)targets;
@end

@interface LoomSceneRun : NSObject
@property (nonatomic, readonly) NSInteger reuses;
- (instancetype)initWithPool:(id<LoomTargetPool>)pool;
- (BOOL)draw:(LoomShaderList *)list time:(float)time isStill:(BOOL)isStill shaders:(NSArray<id<MTLRenderPipelineState>> *)shaders
      inputs:(NSArray<id<MTLTexture>> *)inputs samplers:(NSArray<id<MTLSamplerState>> *)samplers into:(id<MTLTexture>)target
          in:(id<MTLCommandBuffer>)frame NS_SWIFT_NAME(draw(_:time:isStill:shaders:inputs:samplers:into:in:));
@end

@interface LoomSceneLayer : CAMetalLayer
@property (class, nonatomic) CFTimeInterval coveredDelay;
@property (nonatomic, weak, nullable) LoomMacDisplay *owner;
@property (nonatomic) BOOL isCovered;
@property (nonatomic, readonly) NSUInteger targetCount;
+ (BOOL)hasPipelines:(uint64_t)wanted text:(const uint8_t *)text length:(size_t)length display:(nullable LoomMacDisplay *)display;
+ (BOOL)hasProgram:(uint64_t)identifier text:(const uint8_t *)text length:(size_t)length display:(nullable LoomMacDisplay *)display;
+ (NSArray<CALayer *> *)stillsUnder:(NSArray<CALayer *> *)roots NS_SWIFT_NAME(stills(under:));
- (BOOL)takesFrame;
- (BOOL)draw:(const uint64_t *)words count:(size_t)count bytes:(const uint8_t *)bytes length:(size_t)length store:(LoomSceneStore *)store;
@end

NS_ASSUME_NONNULL_END
