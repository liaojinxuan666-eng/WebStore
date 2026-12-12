#import <UIKit/UIKit.h>

@interface DemoViewController : UIViewController
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, assign) NSInteger counter;
@end

@implementation DemoViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.08 blue:0.13 alpha:1.0];

    UILabel *header = [[UILabel alloc] initWithFrame:CGRectMake(24, 120, 340, 44)];
    header.text = @"Real ARM64 IPA in WebStore!";
    header.textColor = [UIColor whiteColor];
    header.font = [UIFont boldSystemFontOfSize:24];
    [self.view addSubview:header];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(24, 180, 340, 36)];
    label.text = @"UIKit 视图由 WASM JIT 转译的 ARM64 代码创建";
    label.textColor = [UIColor lightGrayColor];
    label.font = [UIFont systemFontOfSize:15];
    [self.view addSubview:label];
    self.titleLabel = label;

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.frame = CGRectMake(24, 240, 220, 50);
    btn.backgroundColor = [UIColor systemBlueColor];
    [btn setTitle:@"点击触发 ARM64 回调" forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.layer.cornerRadius = 12;
    [btn addTarget:self action:@selector(onTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:btn];
}

- (void)onTap:(id)sender {
    self.counter += 1;
    NSString *msg = [NSString stringWithFormat:@"ARM64 回调触发次数: %ld", (long)self.counter];
    self.titleLabel.text = msg;
}

@end

@interface DemoAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation DemoAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    self.window.rootViewController = [[DemoViewController alloc] init];
    [self.window makeKeyAndVisible];
    return YES;
}

@end

int main(int argc, char * argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([DemoAppDelegate class]));
    }
}
