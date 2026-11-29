#import "LPPriceRules.h"

@implementation LPPriceRules

- (instancetype)initWithFreeShippingAbove:(NSInteger)cents {
    self = [super init];
    if (self) {
        _freeShippingAbove = cents;
        _history = [NSMutableArray array];
    }
    return self;
}

- (BOOL)qualifiesForFreeShipping:(NSInteger)orderCents {
    return orderCents >= self.freeShippingAbove;
}

- (NSInteger)bulkDiscountForQuantity:(NSInteger)quantity unitCents:(NSInteger)unit {
    if (quantity < 10 || unit <= 0) {
        return 0;
    }
    NSInteger percent = quantity >= 50 ? 15 : 5;
    return quantity * unit * percent / 100;
}

- (nullable NSString *)couponCodeForTier:(NSInteger)tier {
    if (tier == 0) {
        return nil;
    }
    return [NSString stringWithFormat:@"TIER%ld", (long)tier];
}

- (void)recordPurchase:(NSInteger)cents {
    [self.history addObject:@(cents)];
    NSLog(@"purchase %ld", (long)cents);
}

@end

BOOL LPIsValidSku(NSString *sku) {
    return sku.length >= 3 && [sku hasPrefix:@"SKU"];
}
