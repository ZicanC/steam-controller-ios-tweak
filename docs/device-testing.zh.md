# 真机测试指南

这份指南对应交接文档的第 1–4 步。代码已经在模拟器里（包括模拟器版 LiveContainer）用
合成数据跑通，但**还没有接触过真实的手柄和 iPad**。协议来自对 SDL 和 Linux 驱动源码的阅读，
所以第一次真机测试很可能要根据日志调整几处。下面每一步都写了"看到什么算通过"和
"没通过时把什么发回来"。

所有判断都以日志文件 `SCTweak.log` 为准，它和 dylib 在同一个文件夹里。

## 准备

在 Mac 上构建（需要 Xcode）：

```bash
make ios testapp probe
```

得到三样东西：

| 文件 | 用途 |
|---|---|
| `build/ios/SCTweak.dylib` | 插件本体 |
| `build/ios/SCTestApp.ipa` | 测试用的"假游戏"，只用公开 API 读手柄和陀螺仪，并把读到的东西显示在屏幕上 |
| `build/mac/scprobe` | 在 Mac 上直接连手柄的命令行工具，用的是和插件相同的蓝牙和解析代码 |

如果 `make` 提示找不到 iOS SDK，先执行：

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

## 第 0 步（强烈建议先做）：在 Mac 上用 scprobe 连手柄

这一步不需要 iPad，几分钟就能回答最关键的硬件问题：特征值是否存在、IMU 能否被打开、
各轴方向对不对。

1. 在 Mac 的"系统设置 > 蓝牙"里把手柄配对上。
2. 运行：

   ```bash
   ./build/mac/scprobe
   ```

   第一次运行 macOS 会询问蓝牙权限，允许即可。
3. 动一动摇杆、按几个键、转动手柄，终端会打印解码后的摇杆、按键和陀螺仪数值。

通过的标志（终端或当前目录下的 `SCTweak.log`）：

- `BLE: GATT table of the Valve service` 后面列出特征值，其中有 `100F6C7A` 或 `100F6C7C`（输入）
  和 `100F6C34`（命令）。
- `BLE: first state report (0x45 on …)` 或 `(0x47 on …)`。
- `core: IMU is live (timestamp advancing)`。
- `core: IMU timestamp unit confirmed …`（陀螺仪开始工作后大约 5 秒出现）。如果出现的是 `counts in a different unit than documented`，
  插件会自动换算，功能不受影响，但请把这一行发给我；如果是 `does not behave like a clock`，
  插件会改用包到达的时间（稍微不那么平滑），这时请连同一份 `rawDump` 录制一起发给我。
- 手柄静置几秒后出现 `core: gyro zero offset learned … |accel| at rest 1.0xx G`。静止时的
  `|accel|` 应该接近 1.000。
- 如果日志里出现 `the accelerometer has read … set accelScale = …`，说明加速度计的量程和假设的
  不一样，按它给的数值在配置里设置 `accelScale` 即可，并请把这一行发给我。

如果这一步就卡住，把 `SCTweak.log` 发回来即可，不用继续往下做。

## 第 1 步：iPadOS 自己怎么看待这个手柄

已知情况（2026-12-19 真机观察）：iPad 能连上手柄，但把它当成**键盘**（和鼠标），而不是
游戏手柄。这是手柄固件的"蜥蜴模式"（lizard mode）：只要主机没有发命令关掉它，手柄就自己
模拟键盘和鼠标——十字键是方向键，A 是回车，右触控板是鼠标，等等。

这说明两件事：

- iPadOS 没有把它发布成 `GCController`，所以插件的假手柄是必需的（`native` 这个设置基本用不上）。
- 插件连上后每 2 秒发一次的那条命令，除了打开陀螺仪，同时也负责关掉蜥蜴模式。所以
  **"键盘行为是否停止"是判断命令有没有生效的最直观标志**：游戏运行期间，按十字键不应该再
  产生方向键效果，右触控板不应该再移动鼠标指针。退出游戏几秒后手柄会自己恢复键盘模式，这是正常的。

可以顺手确认的（不挂插件运行 SCTestApp）：`controllers:` 一行应该没有这个手柄；
按手柄的键，测试 App 里的手柄数值不会变。

## 第 2 步：安装插件（对应文档第 1、2 步：连接 + 解析 + 开启 IMU）

1. 把 `SCTweak.dylib` 传到 iPad（隔空投送或"文件"App）。每次都用新构建出来的文件，不要用
   已经导入过 LiveContainer 的那一份。
2. LiveContainer > Tweaks > "+" > 新建文件夹，例如 `SteamController`。
3. 点进这个文件夹 > "+" > Import Tweak > 选 `SCTweak.dylib`。它必须直接放在这个文件夹里。
   **只放这一份**：不要在 Tweaks 的顶层（全局）文件夹里再放一份，否则同一个插件会被加载两次
   （第二份会自己退出，并在日志里写一行 `SCTweak is loaded TWICE`，告诉你两份各在哪里）。
   更新时先删掉旧的那一行再导入新的。
4. Apps > 长按 SCTestApp > Settings > Tweak Folder > 选 `SteamController`。
   确认 "Don't Inject TweakLoader" 是关闭的。
5. 首次测试用普通的 Run 启动，不要用 Multitask。
6. 系统询问"LiveContainer 想要使用蓝牙"时选允许。

日志位置："文件"App > 我的 iPad > LiveContainer > Tweaks > SteamController > `SCTweak.log`。

按顺序应当看到这些行：

| 日志行 | 含义 |
|---|---|
| `---- 日期: log opened by process N ----` 和 `==== SCTweak 0.1.0 …` | 插件被加载了。连这两行都没有，说明 dylib 没被注入（看 LiveContainer 的报错） |
| `config: looked for …/SCTweak.conf: …` | 配置文件找没找到、用什么编码读的；文件名写错（比如多了 `.txt`）会在这里列出来 |
| `gc: hooks: …` 和 `cm: hooked 29 of 29 …` | 两组 hook 安装成功 |
| `init: done; waiting for the app to finish launching` → `app finished launching, starting` | 游戏启动完成，插件开始工作 |
| `gc: selftest finished: N passed, 0 failed` | 假手柄机制在这台 iPad 上可用。有 FAIL 的话把那几行发给我 |
| `gc: probe: the system lists N controller(s) at launch` | 第 1 步的问题在日志里的答案 |
| `gc: keyboard / mouse at launch: …` | 系统是否列出了键盘/鼠标（处于键盘模式的手柄会出现在这里） |
| `BLE: Bluetooth authorization before creating the central manager: N (…)` | 蓝牙权限状态。0 表示接下来会弹出授权询问 |
| `BLE: … one service at a time …` 及其后四行 | 系统是通过哪个服务找到这只"已连接"的手柄的 |
| `BLE: find pass …` / `BLE: connected to …` | 找到并连上手柄 |
| `BLE: GATT table of the Valve service …` | 手柄的特征值表（第一次真机测试最有价值的信息之一） |
| `BLE: first state report …` | 收到第一个 45 字节输入包 |
| （可能出现）`BLE: no state report 3 s after subscribing …; sending the maintenance message now` | 手柄在键盘模式下没有主动发包，插件先把"关键盘模式 + 开陀螺仪"的命令发过去。这本身不是错误，请留意之后有没有出现 `first state report` |
| `BLE: write … with response …: ok` 和 `feature write length settled at N bytes` | 开启 IMU 的命令被手柄接受 |
| `core: IMU is live (timestamp advancing)` | 陀螺仪数据开始流动 |
| `BLE: report rate … Hz` | 实际回报率 |

之后每隔几秒有一行 `status | …` 汇总。

常见卡点：

- **游戏里手柄仍然像键盘/鼠标**（方向键、鼠标指针还在动）：关蜥蜴模式的命令没有生效。看日志里
  `BLE: write … <- maintenance` 那些行是 `ok` 还是 `FAILED`；先试 `linuxInit = 1`。

- **一直是 `BLE: still looking`**：手柄没有处于"已连接到 iPad"的状态。在"设置 > 蓝牙"里确认
  它显示"已连接"；或者在配置里设 `bleRescan = 30` 让插件反复扫描。如果手柄的蓝牙名不是以
  `Steam` 开头，日志里的 `candidate` 行会列出看到的名字，把它填到 `bleNamePrefix`。
- **连上了但没有 `first state report`**：正常情况下 3 秒后插件会主动发一次命令（见上表）。
  如果之后仍然没有，按一下手柄上的任意键再等几秒；还不行就把整份日志发给我（GATT 表和
  `write … (no state report yet): ok / FAILED` 那几行是关键）。
- **配置好像没生效**：看 `config:` 开头的几行。写错的数值会有 `REJECTED` 提示并说明实际使用的
  值；拼错的键会出现在 `not used in this run` 那一行里。
- **有输入包但 IMU 不动**（`the IMU timestamp is not advancing`）：先试 `linuxInit = 1`，
  再试 `featureLen = short`。
- **日志提示配对信息问题**（`forget the controller in Settings`）：照做，在蓝牙设置里忽略设备
  后重新配对。

## 第 3 步：假手柄（对应文档第 3 步）

仍然用 SCTestApp，挂着插件运行。

通过的标志：

- 屏幕上 `controllers:` 多出一个 `Xbox Wireless Controller`，并且 `current:` 显示的是它。
- 推左摇杆、按 A/B/X/Y、肩键、扳机、十字键、两个摇杆按下、Menu/View，屏幕上对应的值都跟着变。
- `handlers:` 一行里的 `profile`、`rStick`、`A-press` 三个计数在对应操作时会涨
  （说明"轮询"和"回调"两种读法都通）。
- 关掉手柄约 2 秒后，屏幕上的手柄消失，`notes:` 一行的 `disconnect` 加一；重新打开后又出现。

需要留意并告诉我的：

- Menu 和 View 是不是和手感相反（可以用 `swapMenuView = 1` 对调）。
- 背键 L4/L5/R4/R5 是否有反应（它们对应 Xbox Elite 的四个拨片）。
- 如果第 1 步里系统已经原生列出了手柄：日志里会有一行 `native=…` 说明插件做了什么选择。
  默认是 `preferNative`（让位给系统的手柄）。想强制用插件的假手柄就设 `native = preferFake`。

## 震动

### 游戏震动

游戏通过手柄震动接口（GCDeviceHaptics / CoreHaptics）发出的震动，插件转给手柄的两个马达：
"沉闷"的震动主要在左边的大马达，"清脆"的主要在右边。

在 SCTestApp 里点 **震动测试**：先 0.4 秒沉闷的震动，停 0.3 秒，再 0.4 秒清脆的震动。
日志里会依次出现：

```
haptics: the game asked the controller for its haptics
haptics: the game made a rumble engine for 'Default'
haptics: rumble left 0.80 right 0.40
haptics: rumble left 0.00 right 0.00
haptics: rumble left 0.40 right 0.80
haptics: rumble left 0.00 right 0.00
BLE: write 100F6CB5 <- rumble low=… high=…
```

如果日志里有 `haptics: rumble …` 但手柄不震，看 `BLE: rumble write …` 是 ok 还是 FAILED；
如果连 `haptics:` 行都没有，说明游戏没有用手柄震动接口（有的游戏只震 iPhone 本身）。
强度用 `rumbleStrength`（0–2）调，`rumble = 0` 关闭。

### 触控板震感

手柄只有在键盘模式下才会自己给触控板震感，插件关掉键盘模式后就由插件来发：

- 按下触控板时"咔嗒"一下，松开时轻一点再一下；
- 触控板当摇杆用时，拇指每滑过一小段距离"嘀嗒"一下；
- 触控板当十字键用时，每个方向按下和松开时各"嘀嗒"一下（和 Steam 的十字键一样）。

日志里开头几次会写 `core: trackpad haptic: right pad, tick, 150 us` 这样的行，以及
`BLE: write 100F6CB6 <- trackpad pulse …`。如果出现 `the controller has no pulse characteristic`，
说明这只手柄没有对应的蓝牙特征值，请把日志里的 GATT 表发给我。
强度用 `padHapticStrength`（0.1–3）调，密度用 `padTickDistance`（越小越密），`padHaptics = 0` 关闭。
这些在测试 App 的设置页"震动"一节里也能改。

也可以先在 Mac 上用 `scprobe` 试：连上手柄 1.5 秒后它会震 0.4 秒，然后左右触控板各"咔嗒"一下。

## 用测试 App 设置映射并生成插件

不想手写配置文件的话，可以直接在 SCTestApp 里设置：

1. 打开 SCTestApp，点右上方的 **按键映射 / 生成插件**。
2. 设置背键、触控板、手柄身份、陀螺仪等；改过的项会显示成蓝色。
3. 点 **生成 SCTweak.dylib…** → **保存到"文件"…**，在"文件"里找到
   我的 iPad > LiveContainer > Tweaks > 你的插件文件夹，保存并替换原来的 `SCTweak.dylib`。
   （也可以先存到别处，再在 LiveContainer 的 Tweaks 里删掉旧的、导入新的。）
   保存时如果问"替换"还是"保留两者"，选**替换**：同一文件夹里有两个插件会互相冲突。
4. 从 LiveContainer 重新启动游戏。生成的文件故意不带签名，LiveContainer 启动游戏前会自动给它签名。
   如果 LiveContainer 提示加载插件失败，到 Tweaks 里打开这个文件夹，点签名按钮手动签一次。

生成的 dylib 把设置写在了自己里面，不需要额外的配置文件；日志开头会有一行
`config: N settings built into this dylib …` 列出这些设置。规则：

- 同一文件夹里如果有 `SCTweak.conf`，它的设置**优先**于 dylib 里的设置。
- 不同游戏想用不同映射，就在 LiveContainer 里建不同的插件文件夹，各放一个生成的 dylib。
- 设置会保存在 SCTestApp 里，下次打开还在；"全部恢复默认"可以清空。
- 也可以只导出 `SCTweak.conf`（**只导出 SCTweak.conf…**），放到插件文件夹里。

## 触控板和背键

### 触控板

默认左触控板当**十字键**，右触控板当**浮动右摇杆**：

- 右触控板：拇指落在哪里，哪里就是摇杆中心；从落点往外滑就推动摇杆，滑出一定距离后中心会
  跟着拇指走，所以往回滑能立刻反向；拇指抬起摇杆回中。用法和手机上"在屏幕右侧拖动转视角"
  一样（参考了 NX2Apple 所基于的 nxnative 触屏右摇杆的做法）。
- 左触控板：拇指离中心超过四分之一时，按所在方向（8 个方向，每个 45°）按下十字键；拇指放在中间附近不触发。
- 触控板和真实摇杆同时有效，每个轴取偏得更远的那个。

在 SCTestApp 里检查：右触控板上落指不动时 `R stick` 为 0，向右滑变正、向上滑变正，抬起回 0；
左触控板按向右侧时 `dpad` 显示 `+1 +0`。

可选模式（配置里的 `leftPad` / `rightPad`）：`off`、`dpad`、`leftStick` / `rightStick`（按位置，
触控板中心就是摇杆中心）、`leftSwipe` / `rightSwipe`（浮动）。浮动摇杆太灵敏或太迟钝就调
`padSwipeRadius`（默认 0.35，可设 0.05–2，越小越灵敏）。

### 背键 L4 / L5 / R4 / R5

默认每个背键是自己的"拨片"（相当于 Xbox Elite 手柄的 Paddle 1–4）。SCTestApp 里看 `paddles`
一行：按 R4、R5、L4、L5 分别对应 P1、P2、P3、P4。认识拨片的游戏里，按键提示可能显示成
M1–M4：R4 = M1，L4 = M2，R5 = M3，L5 = M4。

**注意**：大多数游戏不认识拨片，背键在游戏里会没有反应。这时在配置里把它们映射到普通按键，
例如：

```
mapL4 = a
mapR4 = rb
mapL5 = l3
mapR5 = lb+rb
```

可用的目标：`a b x y lb rb lt rt l3 r3 up down left right menu view steam none`，也可以用 `+`
连起来同时按几个；背键还可以写 `paddle+rb` 这样，既保留拨片又按 RB。两个触控板的按下（click）也能这样映射：`mapLPadClick`、`mapRPadClick`
（默认不按任何键）。日志里的 `core: trackpads: …; extra buttons: …` 一行会写出当前的设置。

## 第 4 步：陀螺仪（对应文档第 4 步）

陀螺仪作为**独立的体感输入**交给游戏，不占用摇杆，有两条路：

- **手柄自己的体感（`GCMotion`）**：支持手柄陀螺仪的游戏和模拟器读这里。
- **iPad 的体感（`CMMotionManager`）**：用 iPad 自身陀螺仪瞄准的游戏读这里。手柄的陀螺仪
  工作时，插件把它替换成手柄的数据。

### 4a. 手柄体感（GCMotion）

在 SCTestApp 里看 `GCMotion rot` 一行：

- 手柄**向左转**，第三个数（z）变**正**；**前端抬起**，第一个数（x）变**正**。
- 手柄静止时三个数都接近 0。
- 转动手柄时右摇杆**不应该**动。

### 4b. iPad 体感（CMMotionManager）

SCTestApp 屏幕上有一个瞄准点和 `cm` 一栏：

- 手柄的 IMU 开始工作后，`gyro push` / `dm push` 两行的数值应该来自手柄：
  转手柄时数值变化，**转 iPad 时不变**。
- 手柄向左转，瞄准点向左；前端抬起，瞄准点向上。横屏、竖屏各试一次。

静止时有漂移：把手柄平放几秒让它学习零点，日志里会出现 `gyro zero offset learned`。

### 方向不对时

1. 在配置里加 `calibrationLog = 1`，重启。
2. 依次做三个动作，每个持续两三秒：平放静止；向左转；前端抬起。
3. 把日志里的 `calib raw gyro …` 那些行发给我，我来给出正确的 `cmGyroMap` / `gcGyroMap`。
   （想自己试的话：这四个 map 的写法见 `SCTweak.conf.example`。）

### 可选：陀螺仪 → 右摇杆

（注意：`hold` / `release` 默认的控制键是"触摸右触控板"，而右触控板默认又是浮动右摇杆，
拇指在上面晃动也会推动摇杆。两者打架时，把 `rightPad` 设成 `off`，或换一个 `gyroStickButton`。）

只给**完全不支持陀螺仪**的游戏用，默认关闭。原因是自带陀螺仪瞄准的游戏一看到右摇杆在动，
就会认为玩家接管了镜头，反而压制陀螺仪瞄准。需要时在配置里设 `gyroStick = always`
（或 `hold` / `release` 配合 `gyroStickButton`，只在按住或松开某个键时生效）。
慢转没反应就调高 `gyroStickMinOutput`（0.1–0.2），方向反了用 `gyroStickInvertX` /
`gyroStickInvertY`，灵敏度用 `gyroStickFullScale`（越小越灵敏）。

## 把什么发回来

最有用的是整份 `SCTweak.log`（如果旁边有 `SCTweak.log.1`，也一起发，日志满 2 MB 后前半段在
那里）。日志是同步写入的，即使游戏崩溃，崩溃前的最后一行也在文件里。如果某一步表现奇怪，
再加一份原始数据：

1. 配置里设 `rawDump = 1`，重启，重现问题（十几秒就够）。
2. 把同一文件夹里的 `SCTweak.raw.log` 一起发回来。

这份原始数据可以在模拟器里原样回放，所以我不需要手柄就能复现和修正问题。重新启动游戏时，
上一次的录制会被保留为 `SCTweak.raw.log.1`，不会被覆盖。

## 现阶段的已知限制

- 只在普通 Run 模式下设计和测试；Multitask（LiveProcess）模式未验证。
- 只读 `controller.input`（iOS 17 新接口）而不读 `extendedGamepad` 的游戏看不到假手柄的输入。
- 触控板还不能当鼠标或触摸屏用，按压力度也没有用上。
- 游戏震动只支持通过手柄震动接口（GCDeviceHaptics）发出的震动；震动的声音类效果（audio 事件）会被忽略。
- 自带 SDL 蓝牙 Steam Controller 驱动的游戏里，两套蓝牙代码可能互相干扰；日志会提示，
  必要时设 `standDownIfSDLBLE = 1`。
