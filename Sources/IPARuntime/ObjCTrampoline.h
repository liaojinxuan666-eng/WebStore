#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^WSGuestMethodCallback)(id selfObj, NSString *selectorName, uint64_t arg0Handle, uint64_t arg1Handle);

@interface WSObjCInvokeResult : NSObject
@property (nonatomic, assign) BOOL ok;
@property (nonatomic, assign) BOOL returnsObject;
@property (nonatomic, strong, nullable) id objectValue;
@property (nonatomic, assign) uint64_t x0;
@property (nonatomic, assign) double d0;
@property (nonatomic, assign) double d1;
@property (nonatomic, assign) double d2;
@property (nonatomic, assign) double d3;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@end

@interface WSObjCTrampoline : NSObject

/// Universal NSInvocation-based objc_msgSend forwarder supporting id, Class, SEL,
/// integer/BOOL, double/CGFloat, CGRect, CGSize, and CGPoint arguments & returns.
+ (WSObjCInvokeResult *)invokeTarget:(id)target
                            selector:(SEL)sel
                          isSuperMsg:(BOOL)isSuperMsg
                          superClass:(nullable Class)superClass
                             gpArgs:(const uint64_t *)gpArgs
                             fpArgs:(const double *)fpArgs
                      objectResolver:(id _Nullable (^)(uint64_t handle))objectResolver
                    selectorResolver:(SEL _Nullable (^)(uint64_t handle))selectorResolver
                     cStringResolver:(const char * _Nullable (^)(uint64_t ptr))cStringResolver;

/// Dynamically registers a guest Objective-C subclass in the host ObjC Runtime.
+ (nullable Class)registerGuestClassNamed:(NSString *)runtimeName
                          superClassNamed:(NSString *)superClassName;

/// Adds a dynamic method IMP on a registered guest class that routes back into WASM.
+ (BOOL)addMethodToClass:(Class)cls
            selectorName:(NSString *)selectorName
               typeEnc:(NSString *)typeEncoding
                callback:(WSGuestMethodCallback)callback;

/// Dynamic ivar/property storage backed by objc_setAssociatedObject for guest classes.
+ (void)setGuestProperty:(nullable id)value forKey:(NSString *)key onObject:(id)obj;
+ (nullable id)guestPropertyForKey:(NSString *)key onObject:(id)obj;

@end

NS_ASSUME_NONNULL_END
