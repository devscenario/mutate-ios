#import <XCTest/XCTest.h>
#import "Geometry.h"

@interface GMRectTests : XCTestCase
@end

@implementation GMRectTests

- (void)testArea {
    XCTAssertEqualWithAccuracy([[GMRect alloc] initWithWidth:3 height:4].area, 12, 0.001);
}

- (void)testSquare {
    XCTAssertTrue([[GMRect alloc] initWithWidth:2 height:2].isSquare);
    XCTAssertFalse([[GMRect alloc] initWithWidth:2 height:3].isSquare);
}

- (void)testScale {
    GMRect *rect = [[GMRect alloc] initWithWidth:2 height:3];
    [rect scaleBy:2];
    XCTAssertEqualWithAccuracy(rect.width, 4, 0.001);
    XCTAssertEqualWithAccuracy(rect.height, 6, 0.001);
}

- (void)testGrow {
    GMRect *rect = [[GMRect alloc] initWithWidth:2 height:3];
    [rect growBy:1];
    XCTAssertEqualWithAccuracy(rect.width, 3, 0.001);
    [rect growBy:-5];
    XCTAssertEqualWithAccuracy(rect.width, 3, 0.001);
}

@end

@interface GMPolylineTests : XCTestCase
@end

@implementation GMPolylineTests

- (void)testLength {
    GMPolyline *line = [GMPolyline new];
    [line addPointX:0 y:0];
    [line addPointX:3 y:4];
    [line addPointX:3 y:10];
    XCTAssertEqualWithAccuracy(line.length, 11, 0.001);
}

- (void)testPointsAbove {
    GMPolyline *line = [GMPolyline new];
    [line addPointX:0 y:1];
    [line addPointX:0 y:5];
    XCTAssertEqual([line pointsAbove:2], 1);
}

@end
