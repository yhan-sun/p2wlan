# P2WLAN Flutter 客户端：HarmonyOS 平台

本目录包含 P2WLAN Flutter 客户端的 HarmonyOS ArkTS 宿主工程，面向 `phone` 与 `2in1` 设备（包名 `com.p2wlan.client`）。上层 UI 与业务逻辑复用 [lib/](../lib/)，核心网络引擎位于 [client/](../../../client/)。

## 工具链

项目依赖版本见 [pubspec.yaml](../pubspec.yaml)（Flutter >=3.47.2，Dart ^3.13.0）。

HarmonyOS 构建使用社区 [OH-Flutter 3.47.5-ohos-1.0.0](https://atomgit.com/oh-flutter/flutter_flutter/tree/3.47.5-ohos-1.0.0)、配套 DevEco Studio 26.0.0、HarmonyOS SDK API 26、Node、ohpm、Hvigor 与 Java（不要混用普通 Flutter SDK）。

Rust 原生库面向 `aarch64-unknown-linux-ohos` 编译，由 Harmony CMake 阶段调用 [`build_harmony_native.sh`](../../../scripts/build_harmony_native.sh) 构建（当前面向 `arm64-v8a`）。

## 构建入口

源码目录保留为 `harmony/`，通过 [flutter_harmony.sh](../scripts/flutter_harmony.sh) 与 [路径适配器](../scripts/harmony_paths.cjs) 自动维护本地 `ohos -> harmony` 符号链接（已由 Git 忽略）。

在 `apps/flutter_client/` 设置 `FLUTTER_OH_ROOT`、`DEVECO_SDK_HOME`、`NODE_HOME`、`JAVA_HOME` 并加入 `PATH` 后运行：

```sh
bash scripts/flutter_harmony.sh pub get
bash scripts/flutter_harmony.sh analyze --no-pub
bash scripts/flutter_harmony.sh test --no-pub
bash scripts/flutter_harmony.sh build hap --debug --no-pub --no-codesign --target-platform ohos-arm64
```

- 宿主生命周期与停止回执测试：`node --test scripts/tests/harmony_extension_lifecycle.test.cjs scripts/tests/harmony_stop_snapshot.test.cjs`（需要系统能解析 TypeScript，或通过 `P2WLAN_TYPESCRIPT_MODULE` 指定模块路径）。
- 未签名构建产物输出至 `build/ohos/hap/entry-default-unsigned.hap`，安装到真机前需在 DevEco Studio 配置调试签名。

## 平台能力说明

- **VPN 与原生生命周期**：UIAbility 通过 VPN Extension 与 Native/Rust 层联动完成系统 VPN 授权、虚拟地址预取、TUN 文件描述符托管与请求级状态回执；DevEco 26 要求 MTU 处于 `576–1500` 区间。
- **本机诊断认证**：Rust 引擎监听 `127.0.0.1:39277` 并生成每次运行的随机 Bearer Token（权限 `0600` 写入应用私有目录），停止后自动清理。
- **插件差异**：`app_links`、`window_manager`、`tray_manager`、`url_launcher` 暂未提供 HarmonyOS 原生实现，当前通过条件判断跳过桌面端行为，核心网络与设置存储均使用应用私有目录运行。

详见 [AGENTS.md](../../../AGENTS.md) 与 [贡献规则](../../../CONTRIBUTING.md)。
