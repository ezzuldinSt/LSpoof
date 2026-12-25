#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// What speeds and distances are shown and typed in. Everything is stored in km/h and meters.
typedef NS_ENUM(NSInteger, LSUnitPreference) {
    LSUnitPreferenceAutomatic,   // Miles where the phone's region measures roads in them.
    LSUnitPreferenceKilometers,
    LSUnitPreferenceMiles
};

FOUNDATION_EXPORT BOOL LSUsesMiles(void);
// What a preference comes to on this phone.
FOUNDATION_EXPORT BOOL LSPreferenceUsesMiles(LSUnitPreference preference);

// "50 km/h", "31 mph"; spoken: "31 miles per hour".
FOUNDATION_EXPORT NSString *LSSpeedText(double kmh);
FOUNDATION_EXPORT NSString *LSSpokenSpeed(double kmh);
// The number alone, to join several speeds under one unit: "50 and 5 km/h".
FOUNDATION_EXPORT NSString *LSSpeedNumber(double kmh);
FOUNDATION_EXPORT NSString *LSSpeedUnit(void);         // "km/h", "mph"
FOUNDATION_EXPORT NSString *LSSpokenSpeedUnit(void);   // "kilometers per hour", "miles per hour"

// For a field the user types a speed into, in the shown unit.
FOUNDATION_EXPORT NSString *LSSpeedFieldText(double kmh);
FOUNDATION_EXPORT double LSKmhFromTypedSpeed(double value);
FOUNDATION_EXPORT BOOL LSTypedSpeedIsValid(double value);
FOUNDATION_EXPORT NSString *LSSpeedRangeText(void);    // "1 to 500 km/h", "1 to 310 mph"

// "1.2 km", "0.8 mi", or in full for VoiceOver. Main thread.
FOUNDATION_EXPORT NSString *LSDistanceText(double meters, BOOL spoken);

NS_ASSUME_NONNULL_END
