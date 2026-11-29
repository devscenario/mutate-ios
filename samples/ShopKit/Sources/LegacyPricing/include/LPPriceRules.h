#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Pricing rules kept in Objective-C: mutate-ios mutates `.m` files next to the Swift ones.
@interface LPPriceRules : NSObject
@property (nonatomic, readonly) NSInteger freeShippingAbove;
@property (nonatomic, readonly) NSMutableArray<NSNumber *> *history;
- (instancetype)initWithFreeShippingAbove:(NSInteger)cents;
- (BOOL)qualifiesForFreeShipping:(NSInteger)orderCents;
- (NSInteger)bulkDiscountForQuantity:(NSInteger)quantity unitCents:(NSInteger)unit;
- (nullable NSString *)couponCodeForTier:(NSInteger)tier;
- (void)recordPurchase:(NSInteger)cents;
@end

BOOL LPIsValidSku(NSString *sku);

NS_ASSUME_NONNULL_END
