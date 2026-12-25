#import "LSUnits.h"
#import "LSSpeed.h"
#import "LSUI.h"
#import "PersistenceManager.h"
#import <MapKit/MapKit.h>

static NSString *LSMeasurementSystem(void) {
    id system = [NSLocale.currentLocale objectForKey:NSLocaleMeasurementSystem];
    return [system isKindOfClass:NSString.class] ? system : @"";
}

BOOL LSUsesMiles(void) { return LSPreferenceUsesMiles(PersistenceManager.shared.unitPreference); }

BOOL LSPreferenceUsesMiles(LSUnitPreference preference) {
    switch (preference) {
        case LSUnitPreferenceKilometers: return NO;
        case LSUnitPreferenceMiles: return YES;
        default: break;
    }
    // The UK is metric except on the road.
    NSString *system = LSMeasurementSystem();
    return [system isEqualToString:@"U.S."] || [system isEqualToString:@"U.K."];
}

NSString *LSSpeedUnit(void) { return LSUsesMiles() ? @"mph" : @"km/h"; }
NSString *LSSpokenSpeedUnit(void) { return LSUsesMiles() ? @"miles per hour" : @"kilometers per hour"; }

NSString *LSSpeedNumber(double kmh) {
    double shown = LSSpeedShown(kmh, LSUsesMiles());
    return LSFormatDecimal(shown, shown < 10 ? 1 : 0);
}
NSString *LSSpeedText(double kmh) { return [NSString stringWithFormat:@"%@ %@", LSSpeedNumber(kmh), LSSpeedUnit()]; }
NSString *LSSpokenSpeed(double kmh) { return [NSString stringWithFormat:@"%@ %@", LSSpeedNumber(kmh), LSSpokenSpeedUnit()]; }

NSString *LSSpeedFieldText(double kmh) { return LSFormatDecimal(LSSpeedShown(kmh, LSUsesMiles()), 1); }
double LSKmhFromTypedSpeed(double value) { return LSSpeedFromShown(value, LSUsesMiles()); }
BOOL LSTypedSpeedIsValid(double value) {
    BOOL miles = LSUsesMiles();
    return isfinite(value) && value >= LSSpeedShownMinimum(miles) && value <= LSSpeedShownMaximum(miles);
}
NSString *LSSpeedRangeText(void) {
    BOOL miles = LSUsesMiles();
    return [NSString stringWithFormat:@"%.0f to %.0f %@", LSSpeedShownMinimum(miles), LSSpeedShownMaximum(miles), LSSpeedUnit()];
}

NSString *LSDistanceText(double meters, BOOL spoken) {
    // Kept: playback refreshes distances up to four times a second.
    static MKDistanceFormatter *brief, *full;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        brief = [[MKDistanceFormatter alloc] init];
        brief.unitStyle = MKDistanceFormatterUnitStyleAbbreviated;
        full = [[MKDistanceFormatter alloc] init];
        full.unitStyle = MKDistanceFormatterUnitStyleFull;
    });
    MKDistanceFormatterUnits units = MKDistanceFormatterUnitsDefault;
    switch (PersistenceManager.shared.unitPreference) {
        case LSUnitPreferenceKilometers: units = MKDistanceFormatterUnitsMetric; break;
        case LSUnitPreferenceMiles:
            units = [LSMeasurementSystem() isEqualToString:@"U.K."] ? MKDistanceFormatterUnitsImperialWithYards : MKDistanceFormatterUnitsImperial;
            break;
        default: break;
    }
    MKDistanceFormatter *formatter = spoken ? full : brief;
    if (formatter.units != units) formatter.units = units;
    return [formatter stringFromDistance:isfinite(meters) ? MAX(0, meters) : 0];
}
