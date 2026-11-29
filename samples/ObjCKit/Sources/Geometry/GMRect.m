#import "Geometry.h"

@implementation GMRect

- (instancetype)initWithWidth:(double)width height:(double)height {
    self = [super init];
    if (self) {
        _width = width;
        _height = height;
    }
    return self;
}

- (double)area {
    double result = self.width * self.height;
    return result;
}

- (BOOL)isSquare {
    return self.width == self.height;
}

- (void)scaleBy:(double)factor {
    self.width *= factor;
    self.height = self.height * factor;
    _resizeCount += 1;
}

- (void)growBy:(double)amount {
    if (amount <= 0) {
        return;
    }
    self.width += amount;
    self.height += amount;
}

@end
