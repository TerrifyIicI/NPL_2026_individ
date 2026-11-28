// $&* clang -framework Foundation -o converter main.m converter.m -fobjc-arc
// $&* ./converter hex2bin input.hex output.bin
// $&* ./converter bin2hex input.bin output.hex 0x0000

#import <Foundation/Foundation.h>

@interface HexConverter : NSObject

+ (NSData *)hexToBinary:(NSString *)hexContent
                  error:(NSError **)error;

+ (NSData *)hexToBinary:(NSString *)hexContent
           startAddress:(uint32_t)base
                 length:(NSUInteger)length
                  error:(NSError **)error;

+ (NSString *)binaryToHex:(NSData *)data
           startAddress:(uint32_t)addr
                  error:(NSError **)error;

@end
