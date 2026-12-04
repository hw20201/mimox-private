# M4-AND-01 真机/模拟器核对：UI 重新附着

本文件是 [M4-AND-01](implementation.md) 的人工验证清单。世代与实例的取舍（同一对象只收同代或更新的推送、换对象时世代取新帧自己的值、断开后旧对象迟到的推送丢弃）已由 `test/core_bridge/android_session_test.dart` 与 `android_core_session_test.dart` 覆盖，这里不再重复。真机要看的是**实际的 UI 重新附着**：UI 进程被杀或重开后，`MainActivity` 重新绑定 `:core`，从服务拿到的会话事实是否就是正在运行的那个服务对象和那一代，并且附着本身不启动、不停止、不重载 VPN。

本片只读：没有任何入口按这些事实做决定，VPN 写权与 FD 移交没有改动。

## 准备

- 本分支构建的 APK。杀 `:core` 进程的步骤需要 `run-as`（debug 构建）或 `adb root`（模拟器）；只有 release 构建时第 3 步标“未做”。
- 准备一份能连接的配置。
- 另开一个终端只看会话事实（`MainActivity` 每次把状态帧交给 Dart 时写一行，不含 secret）：

```powershell
adb logcat -c; adb logcat -s MimoXSession
```

每行形如 `push link=bound state=RUNNING instance=… generation=… auth=granted coreRun=…`。开头的词是这一帧怎么来的：`listen`（Dart 开始监听，交出最后一帧）、`push`（服务推送）、`disconnected`（`:core` 进程退出）。

- 进程号：

```powershell
adb shell pidof io.github.seweratian.mimox
```

```powershell
adb shell pidof io.github.seweratian.mimox:core
```

## 步骤

| # | 操作 | 预期 |
| --- | --- | --- |
| 1 | 打开应用，连接 | logcat 出现 `push link=bound state=RUNNING`，记下 `instance`（下称 I1）、`generation`（G1）、`coreRun`；`auth=granted`；`coreRun` 等于 G1 |
| 2 | **UI 重新附着（重点）**：连接状态下从最近任务里划掉应用，确认 UI 进程号消失、`:core` 进程号不变；等 10 秒后再打开应用 | 首页显示已连接，配置与划掉前相同，没有弹 VPN 授权；logcat 出现 `listen` 与 `push link=bound state=RUNNING instance=I1 generation=G1`（两者先后取决于绑定与监听谁先完成；`listen` 若在推送之前，带的是 `link=unbound`），即同一对象、同一代，`coreRun` 不变；重新打开前后没有新的 `STARTING`／`STOPPING` 帧，通知栏的连接没有中断 |
| 3 | `:core` 被杀：UI 打开时结束 `:core` 进程（`adb shell run-as io.github.seweratian.mimox kill <pid>`，或 root 后 `adb shell kill <pid>`） | logcat 出现 `disconnected link=disconnected state=IDLE`；首页显示未连接，不再显示 I1 的状态。之后（系统重建服务，或再次连接）出现的推送带新的 `instance`（I2 ≠ I1），首页以它为准；之后没有任何一行再带 I1 |
| 4 | UI 与服务都换过之后再附着：在第 3 步之后重新连接（I2 或更新的对象），再按第 2 步划掉并重开 | 同第 2 步，`instance` 与 `generation` 为重开前最后一条的值 |
| 5 | 撤销授权：连接状态下打开另一个 VPN 应用并让它连接（授权转给它；只在系统设置里断开不会收回 MimoX 的授权，不算）；然后划掉并重开应用 | 撤销后的推送 `auth=revoked`；重开后，服务对象没换时仍为 `auth=revoked`，换了新对象时为 `auth=not_granted`（授权已在别处），任何情况下都不是 `granted`，直到再次连接并授权；重开本身不发起连接 |
| 6 | 断开后重开：断开连接，划掉并重开应用 | 首页未连接；`push` 帧 `state=IDLE`，`coreRun=-1`；不出现 `STARTING` |

## 需要带回的结果

每步的 `MimoXSession` logcat 输出（整段即可）、两个进程号、第 2、3、5 步重开后的首页截图，以及机型和 Android 版本。任何一步出现以下情况都停下并带回材料：重开后首页与 logcat 最后一帧不一致；重开后附着引起了新的连接或断开；第 3 步之后又出现带 I1 的帧。
