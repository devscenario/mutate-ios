#import "Geometry.h"
#include <algorithm>
#include <cmath>
#include <vector>

@implementation GMPolyline {
    std::vector<std::pair<double, double>> _points;
}

- (void)addPointX:(double)x y:(double)y {
    _points.push_back(std::make_pair(x, y));
}

- (double)length {
    double total = 0;
    for (size_t i = 1; i < _points.size(); i++) {
        double dx = _points[i].first - _points[i - 1].first;
        double dy = _points[i].second - _points[i - 1].second;
        total += std::sqrt(dx * dx + dy * dy);
    }
    return total;
}

- (NSInteger)pointsAbove:(double)y {
    auto above = [y](const std::pair<double, double> &p) { return p.second > y; };
    return (NSInteger)std::count_if(_points.begin(), _points.end(), above);
}

@end
