//
//  FHModels.m
//  Moonlight (форк FogHub)
//

#import "FHModels.h"

@implementation FHPc
- (instancetype)init {
    if ((self = [super init])) {
        _name = @""; _status = @"?"; _fhLabel = @""; _siteLatencyMs = -1;
    }
    return self;
}
- (BOOL)bookable { return self.playPath != nil; }
- (BOOL)busy { return [self.status rangeOfString:@"Занят"].location != NSNotFound; }
- (NSString *)description {
    return [NSString stringWithFormat:@"<FHPc %ld %@ %@ %@>", (long)self.pcId, self.name, self.status, self.fhLabel];
}
@end

@implementation FHSession
- (instancetype)init {
    if ((self = [super init])) { _pcName = @""; }
    return self;
}
@end

@implementation FHRateLink
@end

@implementation FHGame
- (instancetype)init {
    if ((self = [super init])) { _name = @""; _fhPcCount = -1; _pcCount = -1; }
    return self;
}
@end
