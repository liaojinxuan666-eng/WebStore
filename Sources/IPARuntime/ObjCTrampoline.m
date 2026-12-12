#import "ObjCTrampoline.h"
#import <objc/runtime.h>
#import <objc/message.h>

@implementation WSObjCInvokeResult
@end

@implementation WSObjCTrampoline

+ (WSObjCInvokeResult *)invokeTarget:(id)target
                            selector:(SEL)sel
                          isSuperMsg:(BOOL)isSuperMsg
                          superClass:(nullable Class)superClass
                             gpArgs:(const uint64_t *)gpArgs
                             fpArgs:(const double *)fpArgs
                      objectResolver:(id _Nullable (^)(uint64_t handle))objectResolver
                    selectorResolver:(SEL _Nullable (^)(uint64_t handle))selectorResolver
                     cStringResolver:(const char * _Nullable (^)(uint64_t ptr))cStringResolver {
    WSObjCInvokeResult *res = [[[WSObjCInvokeResult alloc] init] autorelease];
    if (!target || !sel) {
        res.ok = YES;
        res.x0 = 0;
        return res;
    }

    // Fast-path for common alloc/init/retain/release
    if (sel == @selector(retain)) {
        [target retain];
        res.ok = YES;
        res.returnsObject = YES;
        res.objectValue = target;
        return res;
    }
    if (sel == @selector(release) || sel == @selector(autorelease)) {
        res.ok = YES;
        res.x0 = 0;
        return res;
    }

    // Special-case super viewDidLoad / viewWillAppear: to avoid infinite recursion
    if (isSuperMsg && superClass != Nil) {
        if (sel == @selector(viewDidLoad)) {
            IMP superIMP = class_getMethodImplementation(superClass, sel);
            if (superIMP) {
                ((void (*)(id, SEL))superIMP)(target, sel);
            }
            res.ok = YES;
            return res;
        }
        if (sel == @selector(init)) {
            IMP superIMP = class_getMethodImplementation(superClass, sel);
            id outObj = superIMP ? ((id (*)(id, SEL))superIMP)(target, sel) : target;
            res.ok = YES;
            res.returnsObject = YES;
            res.objectValue = outObj;
            return res;
        }
    }

    // Special-case NSString stringWithFormat: (variadic)
    if (target == [NSString class] && sel == @selector(stringWithFormat:)) {
        id fmtObj = objectResolver(gpArgs[0]);
        NSString *fmt = [fmtObj isKindOfClass:[NSString class]] ? (NSString *)fmtObj : @"";
        NSString *formatted = [self formatNSString:fmt arg0:gpArgs[1] arg1:gpArgs[2] objectResolver:objectResolver];
        res.ok = YES;
        res.returnsObject = YES;
        res.objectValue = formatted;
        return res;
    }

    NSMethodSignature *sig = [target methodSignatureForSelector:sel];
    if (!sig) {
        // Fallback for guest-defined synthesized property getter/setter
        NSString *selName = NSStringFromSelector(sel);
        if ([selName hasPrefix:@"set"] && [selName hasSuffix:@":"] && selName.length > 4) {
            NSString *propKey = [self propertyKeyFromSetter:selName];
            id valObj = objectResolver(gpArgs[0]);
            if (valObj) {
                [self setGuestProperty:valObj forKey:propKey onObject:target];
            } else {
                [self setGuestProperty:@(gpArgs[0]) forKey:propKey onObject:target];
            }
            res.ok = YES;
            return res;
        } else if (![selName containsString:@":"]) {
            id stored = [self guestPropertyForKey:selName onObject:target];
            res.ok = YES;
            if ([stored isKindOfClass:[NSNumber class]]) {
                res.x0 = [(NSNumber *)stored unsignedLongLongValue];
            } else if (stored) {
                res.returnsObject = YES;
                res.objectValue = stored;
            }
            return res;
        }
        res.ok = NO;
        res.errorMessage = [NSString stringWithFormat:@"Unrecognized selector -[%@ %@]", NSStringFromClass([target class]), selName];
        return res;
    }

    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    [inv setSelector:sel];

    NSUInteger gpIdx = 0;
    NSUInteger fpIdx = 0;
    NSUInteger numArgs = sig.numberOfArguments;

    for (NSUInteger i = 2; i < numArgs; i++) {
        const char *enc = [sig getArgumentTypeAtIndex:i];
        while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' || *enc == 'O' || *enc == 'R' || *enc == 'V') {
            enc++;
        }

        if (*enc == '@' || *enc == '#') {
            uint64_t raw = gpIdx < 8 ? gpArgs[gpIdx++] : 0;
            id argObj = objectResolver(raw);
            [inv setArgument:&argObj atIndex:i];
        } else if (*enc == ':') {
            uint64_t raw = gpIdx < 8 ? gpArgs[gpIdx++] : 0;
            SEL argSel = selectorResolver(raw);
            [inv setArgument:&argSel atIndex:i];
        } else if (*enc == '*') {
            uint64_t raw = gpIdx < 8 ? gpArgs[gpIdx++] : 0;
            const char *cstr = cStringResolver(raw);
            [inv setArgument:&cstr atIndex:i];
        } else if (*enc == 'd') {
            double v = fpIdx < 8 ? fpArgs[fpIdx++] : 0.0;
            [inv setArgument:&v atIndex:i];
        } else if (*enc == 'f') {
            float v = (float)(fpIdx < 8 ? fpArgs[fpIdx++] : 0.0);
            [inv setArgument:&v atIndex:i];
        } else if (strncmp(enc, "{CGRect=", 8) == 0) {
            CGRect rect = CGRectMake(
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0,
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0,
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0,
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0
            );
            [inv setArgument:&rect atIndex:i];
        } else if (strncmp(enc, "{CGPoint=", 9) == 0) {
            CGPoint pt = CGPointMake(
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0,
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0
            );
            [inv setArgument:&pt atIndex:i];
        } else if (strncmp(enc, "{CGSize=", 8) == 0) {
            CGSize sz = CGSizeMake(
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0,
                fpIdx < 8 ? fpArgs[fpIdx++] : 0.0
            );
            [inv setArgument:&sz atIndex:i];
        } else {
            uint64_t raw = gpIdx < 8 ? gpArgs[gpIdx++] : 0;
            [inv setArgument:&raw atIndex:i];
        }
    }

    @try {
        [inv invokeWithTarget:target];
    } @catch (NSException *ex) {
        res.ok = NO;
        res.errorMessage = [NSString stringWithFormat:@"ObjC Exception: %@ - %@", ex.name, ex.reason];
        return res;
    }

    const char *retEnc = sig.methodReturnType;
    while (*retEnc == 'r' || *retEnc == 'n' || *retEnc == 'N' || *retEnc == 'o' || *retEnc == 'O' || *retEnc == 'R' || *retEnc == 'V') {
        retEnc++;
    }

    res.ok = YES;
    if (*retEnc == 'v') {
        return res;
    } else if (*retEnc == '@' || *retEnc == '#') {
        id retObj = nil;
        [inv getReturnValue:&retObj];
        res.returnsObject = YES;
        res.objectValue = retObj;
    } else if (*retEnc == 'd') {
        double v = 0.0;
        [inv getReturnValue:&v];
        res.d0 = v;
    } else if (*retEnc == 'f') {
        float v = 0.0f;
        [inv getReturnValue:&v];
        res.d0 = (double)v;
    } else if (strncmp(retEnc, "{CGRect=", 8) == 0) {
        CGRect r = CGRectZero;
        [inv getReturnValue:&r];
        res.d0 = r.origin.x; res.d1 = r.origin.y;
        res.d2 = r.size.width; res.d3 = r.size.height;
    } else if (strncmp(retEnc, "{CGPoint=", 9) == 0) {
        CGPoint p = CGPointZero;
        [inv getReturnValue:&p];
        res.d0 = p.x; res.d1 = p.y;
    } else if (strncmp(retEnc, "{CGSize=", 8) == 0) {
        CGSize s = CGSizeZero;
        [inv getReturnValue:&s];
        res.d0 = s.width; res.d1 = s.height;
    } else {
        uint64_t val = 0;
        [inv getReturnValue:&val];
        res.x0 = val;
    }
    return res;
}

+ (nullable Class)registerGuestClassNamed:(NSString *)runtimeName
                          superClassNamed:(NSString *)superClassName {
    Class existing = NSClassFromString(runtimeName);
    if (existing) return existing;

    Class superCls = NSClassFromString(superClassName);
    if (!superCls) superCls = [NSObject class];

    Class newCls = objc_allocateClassPair(superCls, runtimeName.UTF8String, 0);
    if (!newCls) return nil;
    objc_registerClassPair(newCls);
    return newCls;
}

+ (BOOL)addMethodToClass:(Class)cls
            selectorName:(NSString *)selectorName
                 typeEnc:(NSString *)typeEncoding
                callback:(WSGuestMethodCallback)callback {
    SEL sel = NSSelectorFromString(selectorName);
    WSGuestMethodCallback copied = [callback copy];
    NSUInteger colonCount = [[selectorName componentsSeparatedByString:@":"] count] - 1;

    IMP imp = NULL;
    if (colonCount == 0) {
        imp = imp_implementationWithBlock(^(id selfObj) {
            copied(selfObj, selectorName, 0, 0);
        });
    } else if (colonCount == 1) {
        imp = imp_implementationWithBlock(^(id selfObj, id arg0) {
            copied(selfObj, selectorName, (uint64_t)(uintptr_t)arg0, 0);
        });
    } else {
        imp = imp_implementationWithBlock(^BOOL(id selfObj, id arg0, id arg1) {
            copied(selfObj, selectorName, (uint64_t)(uintptr_t)arg0, (uint64_t)(uintptr_t)arg1);
            return YES;
        });
    }

    const char *enc = typeEncoding.length > 0 ? typeEncoding.UTF8String : "v@:";
    return class_replaceMethod(cls, sel, imp, enc) != NULL || class_addMethod(cls, sel, imp, enc);
}

static char kWSGuestPropsKey;

+ (void)setGuestProperty:(nullable id)value forKey:(NSString *)key onObject:(id)obj {
    if (!obj || !key) return;
    NSMutableDictionary *dict = objc_getAssociatedObject(obj, &kWSGuestPropsKey);
    if (!dict) {
        dict = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(obj, &kWSGuestPropsKey, dict, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (value) {
        dict[key] = value;
    } else {
        [dict removeObjectForKey:key];
    }
}

+ (nullable id)guestPropertyForKey:(NSString *)key onObject:(id)obj {
    if (!obj || !key) return nil;
    NSMutableDictionary *dict = objc_getAssociatedObject(obj, &kWSGuestPropsKey);
    return dict[key];
}

+ (NSString *)propertyKeyFromSetter:(NSString *)setter {
    // "setTitleLabel:" -> "titleLabel"
    NSString *mid = [setter substringWithRange:NSMakeRange(3, setter.length - 4)];
    if (mid.length == 0) return mid;
    NSString *first = [[mid substringToIndex:1] lowercaseString];
    return [first stringByAppendingString:[mid substringFromIndex:1]];
}

+ (NSString *)formatNSString:(NSString *)fmt
                        arg0:(uint64_t)arg0
                        arg1:(uint64_t)arg1
              objectResolver:(id _Nullable (^)(uint64_t))objectResolver {
    if ([fmt containsString:@"%ld"] || [fmt containsString:@"%d"] || [fmt containsString:@"%lld"]) {
        NSString *out = [fmt stringByReplacingOccurrencesOfString:@"%ld" withString:[NSString stringWithFormat:@"%ld", (long)arg0]];
        out = [out stringByReplacingOccurrencesOfString:@"%lld" withString:[NSString stringWithFormat:@"%lld", (long long)arg0]];
        out = [out stringByReplacingOccurrencesOfString:@"%d" withString:[NSString stringWithFormat:@"%d", (int)arg0]];
        return out;
    }
    if ([fmt containsString:@"%@"]) {
        id o = objectResolver(arg0);
        return [fmt stringByReplacingOccurrencesOfString:@"%@" withString:o ? [o description] : @"(null)"];
    }
    return fmt;
}

@end
