// $&* clang -framework Foundation -o converter main.m converter.m -fobjc-arc

#import "converter.h"

@implementation HexConverter

+ (uint8_t)parseHexByte:(NSString *)hex error:(NSError **)error {
    unsigned int value;
    NSScanner *scanner = [NSScanner scannerWithString:hex];
    if (![scanner scanHexInt:&value] || ![scanner isAtEnd] || value > 0xFF) {
        if (error) {
            *error = [NSError errorWithDomain:@"HexConverterError"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid hex byte"}];
        }
        return 0;
    }
    return (uint8_t)value;
}

+ (NSData *)hexToBinary:(NSString *)hexContent error:(NSError **)error {
    return [self hexToBinary:hexContent startAddress:0 length:0 error:error];
}

+ (NSData *)conversionError:(NSError **)error message:(NSString *)message {
    if (error) {
        *error = [NSError errorWithDomain:@"HexConverterError" code:7
                                 userInfo:@{NSLocalizedDescriptionKey: message}];
    }
    return nil;
}

+ (NSData *)hexToBinary:(NSString *)hexContent
           startAddress:(uint32_t)base
                 length:(NSUInteger)length
                  error:(NSError **)error {
    NSError *localError = nil;
    if (!error) error = &localError;
    *error = nil;
    // A flat output image is kept in memory. Limit its size before allocation.
    const NSUInteger maxImageSize = 64 * 1024 * 1024;
    if (length > maxImageSize || (uint64_t)base + length > (1ULL << 32)) {
        return [self conversionError:error message:@"Invalid output range"];
    }
    NSMutableDictionary *memory = [NSMutableDictionary dictionary];
    NSArray *lines = [hexContent componentsSeparatedByString:@"\n"];

    uint32_t extendedAddress = 0;
    uint64_t endAddress = base;
    BOOL foundEnd = NO;

    for (NSString *line in lines) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
                            [NSCharacterSet whitespaceAndNewlineCharacterSet]];

        if ([trimmed length] == 0) continue;
        if (foundEnd) return [self conversionError:error message:@"Record after EOF"];

        if (![trimmed hasPrefix:@":"]) {
            if (error) {
                *error = [NSError errorWithDomain:@"HexConverterError"
                                             code:2
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                   @"Line must start with ':'"}];
            }
            return nil;
        }

        NSString *hexData = [trimmed substringFromIndex:1];
        if ([hexData length] < 10) {
            if (error) {
                *error = [NSError errorWithDomain:@"HexConverterError"
                                             code:3
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                   @"Line too short"}];
            }
            return nil;
        }

        uint8_t byteCount = [self parseHexByte:[hexData substringWithRange:NSMakeRange(0, 2)] error:error];
        if (error && *error) return nil;

        if ([hexData length] != 10 + 2 * (NSUInteger)byteCount) {
            return [self conversionError:error message:@"Record length does not match byte count"];
        }

        uint16_t address = ([self parseHexByte:[hexData substringWithRange:NSMakeRange(2, 2)] error:error] << 8) |
                           [self parseHexByte:[hexData substringWithRange:NSMakeRange(4, 2)] error:error];
        if (error && *error) return nil;

        uint8_t recordType = [self parseHexByte:[hexData substringWithRange:NSMakeRange(6, 2)] error:error];
        if (error && *error) return nil;

        // Verify checksum
        uint8_t checksum = 0;
        checksum += byteCount;
        checksum += (address >> 8) & 0xFF;
        checksum += address & 0xFF;
        checksum += recordType;

        NSMutableArray *dataBytes = [NSMutableArray array];
        for (int i = 0; i < byteCount; i++) {
            uint8_t byte = [self parseHexByte:[hexData substringWithRange:NSMakeRange(8 + i*2, 2)] error:error];
            if (error && *error) return nil;
            checksum += byte;
            [dataBytes addObject:@(byte)];
        }

        uint8_t expectedChecksum = [self parseHexByte:[hexData substringWithRange:NSMakeRange(8 + byteCount*2, 2)] error:error];
        if (error && *error) return nil;

        checksum = (-checksum) & 0xFF;
        if (checksum != expectedChecksum) {
            if (error) {
                *error = [NSError errorWithDomain:@"HexConverterError"
                                             code:4
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                   [NSString stringWithFormat:@"Checksum mismatch: expected %02X, got %02X",
                                                    expectedChecksum, checksum]}];
            }
            return nil;
        }

        // Process record types
        if (recordType == 0x00) { // Data
            uint64_t fullAddress = (uint64_t)extendedAddress + address;
            uint64_t recordEnd = fullAddress + byteCount;
            if (fullAddress < base || recordEnd > (uint64_t)base + (length ?: maxImageSize)
                || recordEnd > (1ULL << 32)) {
                return [self conversionError:error message:@"Data record outside output range"];
            }
            for (NSUInteger i = 0; i < byteCount; i++) {
                NSNumber *key = @((uint32_t)(fullAddress + i));
                if ([memory objectForKey:key]) {
                    return [self conversionError:error message:@"Overlapping data records"];
                }
                [memory setObject:[dataBytes objectAtIndex:i] forKey:key];
            }
            endAddress = MAX(endAddress, recordEnd);
        } else if (recordType == 0x01) {
            if (byteCount != 0 || address != 0) {
                return [self conversionError:error message:@"Invalid EOF record"];
            }
            foundEnd = YES;
        } else if (recordType == 0x02) { // Extended Segment Address
            if (byteCount != 2 || address != 0) {
                if (error) {
                    *error = [NSError errorWithDomain:@"HexConverterError"
                                                 code:5
                                             userInfo:@{NSLocalizedDescriptionKey:
                                                       @"Type 02 must have 2 data bytes"}];
                }
                return nil;
            }
            extendedAddress = (([[dataBytes objectAtIndex:0] unsignedCharValue] << 8) |
                             [[dataBytes objectAtIndex:1] unsignedCharValue]) << 4;
        } else if (recordType == 0x04) { // Extended Linear Address
            if (byteCount != 2 || address != 0) {
                if (error) {
                    *error = [NSError errorWithDomain:@"HexConverterError"
                                                 code:6
                                             userInfo:@{NSLocalizedDescriptionKey:
                                                       @"Type 04 must have 2 data bytes"}];
                }
                return nil;
            }
            extendedAddress = (([[dataBytes objectAtIndex:0] unsignedCharValue] << 8) |
                             [[dataBytes objectAtIndex:1] unsignedCharValue]) << 16;
        }
    }

    if (!foundEnd) return [self conversionError:error message:@"Missing EOF record"];

    NSUInteger imageSize = length ?: (NSUInteger)(endAddress - base);
    NSMutableData *result = [NSMutableData dataWithLength:imageSize];
    uint8_t *bytes = [result mutableBytes];
    if (imageSize > 0) memset(bytes, 0xFF, imageSize);
    for (NSNumber *addrNum in memory) {
        NSUInteger offset = [addrNum unsignedIntValue] - base;
        bytes[offset] = [[memory objectForKey:addrNum] unsignedCharValue];
    }

    return result;
}

+ (NSString *)binaryToHex:(NSData *)data startAddress:(uint32_t)addr error:(NSError **)error {
    NSMutableString *result = [NSMutableString string];
    const uint8_t *bytes = [data bytes];
    NSUInteger length = [data length];

    if ((uint64_t)length > (1ULL << 32) - addr) {
        [self conversionError:error message:@"Input exceeds the Intel HEX address range"];
        return nil;
    }

    uint16_t upper = 0;
    for (NSUInteger offset = 0; offset < length;) {
        uint32_t absolute = (uint32_t)((uint64_t)addr + offset);
        uint16_t nextUpper = absolute >> 16;
        uint16_t currentAddr = absolute & 0xFFFF;
        if (nextUpper != upper) {
            upper = nextUpper;
            uint8_t checksum = -(0x06 + (upper >> 8) + (upper & 0xFF));
            [result appendFormat:@":02000004%04X%02X\n", upper, checksum];
        }
        NSUInteger chunkSize = MIN(MIN(16, length - offset), 0x10000 - (NSUInteger)currentAddr);

        uint8_t checksum = 0;
        checksum += (uint8_t)chunkSize;
        checksum += (currentAddr >> 8) & 0xFF;
        checksum += currentAddr & 0xFF;
        checksum += 0x00; // record type

        [result appendFormat:@":%02X%04X00", (uint8_t)chunkSize, currentAddr];

        for (NSUInteger i = 0; i < chunkSize; i++) {
            uint8_t byte = bytes[offset + i];
            checksum += byte;
            [result appendFormat:@"%02X", byte];
        }

        checksum = (-checksum) & 0xFF;
        [result appendFormat:@"%02X\n", checksum];
        offset += chunkSize;
    }

    // EOF record
    [result appendString:@":00000001FF\n"];

    return result;
}

@end
