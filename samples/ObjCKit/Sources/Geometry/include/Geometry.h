#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface GMRect : NSObject
@property (nonatomic) double width;
@property (nonatomic) double height;
@property (nonatomic, readonly) NSInteger resizeCount;
- (instancetype)initWithWidth:(double)width height:(double)height;
- (double)area;
- (BOOL)isSquare;
- (void)scaleBy:(double)factor;
- (void)growBy:(double)amount;
@end

/// Path length of a polyline (Objective-C++ inside).
@interface GMPolyline : NSObject
- (void)addPointX:(double)x y:(double)y;
- (double)length;
- (NSInteger)pointsAbove:(double)y;
@end

NS_ASSUME_NONNULL_END
