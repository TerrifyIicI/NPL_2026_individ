// $&* clang -framework Foundation -o converter main.m converter.m -fobjc-arc
// $&* ./converter hex2bin input.hex output.bin
// $&* ./converter bin2hex input.bin output.hex 0x0000

#import <Foundation/Foundation.h>
#import "converter.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 4) {
            fprintf(stderr, "Usage:\n");
            fprintf(stderr, "  %s hex2bin <input.hex> <output.bin> [base_address length]\n", argv[0]);
            fprintf(stderr, "  %s bin2hex <input.bin> <output.hex> <start_address>\n", argv[0]);
            return 1;
        }

        NSString *command = [NSString stringWithUTF8String:argv[1]];
        NSString *inputPath = [NSString stringWithUTF8String:argv[2]];
        NSString *outputPath = [NSString stringWithUTF8String:argv[3]];

        NSError *error = nil;

        if ([command isEqualToString:@"hex2bin"]) {
            // Read HEX file
            NSString *hexContent = [NSString stringWithContentsOfFile:inputPath
                                                             encoding:NSUTF8StringEncoding
                                                                error:&error];
            if (error) {
                fprintf(stderr, "Error reading file: %s\n",
                       [[error localizedDescription] UTF8String]);
                return 1;
            }

            // Convert to binary
            NSData *binaryData;
            if (argc == 6) {
                unsigned int base;
                long long length;
                NSScanner *baseScanner = [NSScanner scannerWithString:
                    [NSString stringWithUTF8String:argv[4]]];
                NSScanner *lengthScanner = [NSScanner scannerWithString:
                    [NSString stringWithUTF8String:argv[5]]];
                if (![baseScanner scanHexInt:&base] || ![baseScanner isAtEnd]
                    || ![lengthScanner scanLongLong:&length] || ![lengthScanner isAtEnd]
                    || length <= 0 || (unsigned long long)length > NSUIntegerMax) {
                    fprintf(stderr, "Error: invalid base address or length\n");
                    return 1;
                }
                binaryData = [HexConverter hexToBinary:hexContent startAddress:base
                                               length:(NSUInteger)length error:&error];
            } else if (argc == 4) {
                binaryData = [HexConverter hexToBinary:hexContent error:&error];
            } else {
                fprintf(stderr, "Error: provide both base address and length\n");
                return 1;
            }
            if (!binaryData) {
                fprintf(stderr, "Error converting HEX to binary: %s\n",
                        [[error localizedDescription] UTF8String]);
                return 1;
            }

            if (![binaryData writeToFile:outputPath atomically:YES]) {
                fprintf(stderr, "Error writing file: %s\n", [outputPath UTF8String]);
                return 1;
            }

            printf("Successfully converted %s to %s (%lu bytes)\n",
                   [inputPath UTF8String],
                   [outputPath UTF8String],
                   (unsigned long)[binaryData length]);

        } else if ([command isEqualToString:@"bin2hex"]) {
            if (argc < 5) {
                fprintf(stderr, "Error: bin2hex requires start address\n");
                fprintf(stderr, "Usage: %s bin2hex <input.bin> <output.hex> <start_address>\n",
                       argv[0]);
                return 1;
            }

            // Parse start address
            NSString *addrString = [NSString stringWithUTF8String:argv[4]];
            unsigned int startAddress = 0;
            NSScanner *scanner = [NSScanner scannerWithString:addrString];
            if (![scanner scanHexInt:&startAddress] || ![scanner isAtEnd]) {
                fprintf(stderr, "Error: invalid start address format\n");
                return 1;
            }

            // Read binary file
            NSData *binaryData = [NSData dataWithContentsOfFile:inputPath];
            if (binaryData == nil) {
                fprintf(stderr, "Error reading file: %s\n", [inputPath UTF8String]);
                return 1;
            }

            // Convert to HEX
            NSString *hexContent = [HexConverter binaryToHex:binaryData
                                               startAddress:startAddress
                                                      error:&error];
            if (error) {
                fprintf(stderr, "Error converting binary to HEX: %s\n",
                       [[error localizedDescription] UTF8String]);
                return 1;
            }

            // Write HEX file
            [hexContent writeToFile:outputPath
                         atomically:YES
                           encoding:NSUTF8StringEncoding
                              error:&error];
            if (error) {
                fprintf(stderr, "Error writing file: %s\n",
                       [[error localizedDescription] UTF8String]);
                return 1;
            }

            printf("Successfully converted %s to %s (start address: 0x%X)\n",
                   [inputPath UTF8String],
                   [outputPath UTF8String],
                   startAddress);

        } else {
            fprintf(stderr, "Error: unknown command '%s'\n", [command UTF8String]);
            fprintf(stderr, "Valid commands: hex2bin, bin2hex\n");
            return 1;
        }

        return 0;
    }
}
