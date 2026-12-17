#ifndef CoreBluetoothManagerProtocol_h
#define CoreBluetoothManagerProtocol_h

#ifdef __OBJC__
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The Bluetooth operations the bridge needs from the app. Every method is
/// called on the background thread that is driving the dive computer, and may
/// block.
@protocol CoreBluetoothManagerProtocol <NSObject>
- (BOOL)connectToDevice:(NSString *)address;

/// Whether the peripheral is connected.
- (BOOL)getPeripheralReadyState;
- (BOOL)discoverServices;
- (BOOL)enableNotifications;
- (BOOL)writeData:(NSData *)data;

/// Waits for the next notification and returns it whole. Returns nil if none
/// arrives in time.
- (nullable NSData *)readDataPartial:(int)requested;

/// Ends the bridge's use of the peripheral. Also called after a
/// `connectToDevice:` that returned NO, so anything that call changed can be
/// put back.
- (void)close;

@optional

/// Sets how long later reads may wait, in milliseconds. A negative value means
/// no limit. An adapter that implements this must apply it to
/// `readDataPartial:`: a read that returns nil while the peripheral is still
/// connected is then reported to the driver as a timeout, which most drivers
/// answer by trying again.
- (void)setReadTimeout:(int)milliseconds;

/// Discards notifications that have arrived but have not been read. Drivers
/// ask for this before a command, so that an old reply is not taken for the
/// new one.
- (void)purgeReceivedData;

/// Reads a characteristic's value directly, or returns nil if that fails.
/// Needed to download from Cressi computers.
- (nullable NSData *)readCharacteristic:(NSUUID *)uuid;

/// Returns the PIN code the dive computer is showing, normally by asking the
/// user for it, or nil if they cancel. Needed the first time an Aqualung i330R
/// or Apeks DSX is opened.
- (nullable NSString *)requestPINCode;

/// Returns the access code last passed to `storeAccessCode:` for this
/// peripheral, or nil. With it, the PIN code is not needed again.
- (nullable NSData *)storedAccessCode;

/// Saves an access code for this peripheral. It grants access to the dive
/// computer, so it belongs in the Keychain.
- (void)storeAccessCode:(NSData *)code;
@end

// Sets the BLE manager that the next device opened will use. An open device
// keeps its own manager until it is closed, so a second device can be opened
// with another manager meanwhile. Closing a device clears the manager set here
// if it is the one that device used; set it again before the next open.
void setBLEManager(id<CoreBluetoothManagerProtocol> _Nullable manager);

NS_ASSUME_NONNULL_END

#else
typedef void * CoreBluetoothManagerProtocol;
#endif

#endif /* CoreBluetoothManagerProtocol_h */
