# VoxPiano 钢琴自动伴奏

面向 Gowin GW5AT-LV60PG484AC1/I0、50 MHz 的拾音钢琴与自动伴奏 FPGA 源码整理副本。保留必要 RTL、工程、CST/SDC、ADC IP 包装、内嵌音色 ROM 和少量短事件金标；不包含录音、试听音频、位流、工具安装包或历史实现产物。

## 当前状态

- `candidate_summer_b_variety_c1i0/`：当前自动伴奏候选，顶层 `top_causal_summer_b`。现场最新 `b_harmony_soft.v` 已恢复原始评分项并采用 Q16 指数 LUT，来自 slim 后续修复；不是仅保存旧 E67 PIANO12。
- 历史 slim 的 Logic **25326/59904** 是此前近似评分版本的记录，不能归用于本副本最新源码。旧版本音乐等价未通过：`delivery_short/slim_vs_gold_chords.json` 记录金标 19 个和弦事件、旧 slim 仅 1 个。
- 同目录较新的 `compare_report.json` 记录恢复评分后 Python 层 `chord_ok=true`、`acc_ok=true`。这只是既有 Python 比较结果，本次未复跑；最新 RTL 尚未完成事件对拍、音乐等价验证、资源验证或 PnR，不能视为可烧录交付。此前还记录过 `midi_phase_lut` 被优化清除的警告，后续需检查实际语音相位网络。
- `candidate_piano_c1i0/`：独立钢琴基线，顶层 `top_mic_local_v4_onset_diag_v3`。原交付说明记录 Fmax 50.257 MHz、Setup WNS +0.102 ns、Hold 违例 0，未烧录；不含当前 B 自动伴奏。此处是源码副本，本次未重新构建或验证。

SDC 主要覆盖 50 MHz 主时钟，外部接口时序约束并不完整；既有时序结论应按约束覆盖范围理解。

## 依赖与构建

需要 Gowin EDA（原 IP/报告版本 V1.9.12.04，64-bit）、GW5AT-60B 器件支持及适用工具许可。必要器件原语如 `ADC_SAR` 来自 Gowin 库，本副本不提供工具或原语实现。短事件 JSON 的查看和历史比较脚本需要 Python 3 标准库。

在仓库根目录启动命令行，使用本机 Gowin `gw_sh`（不在 PATH 时替换为其安装路径）。脚本根据自身位置定位工程，不依赖原工作区盘符。

```text
gw_sh tools/run_summer_b_syn_only.tcl
```

上面命令仅综合当前候选。完成 RTL 事件对拍及资源检查后，才考虑候选 PnR：

```text
gw_sh tools/run_summer_b_c1i0_syn_pnr.tcl
```

独立基线完整构建：

```text
gw_sh tools/run_piano_c1i0_syn_pnr.tcl
```

也可在 Gowin IDE 打开各自 `gw_proj/*.gprj`，使用对应顶层、SystemVerilog 2017 和 50 MHz。候选需保留 `rtl_b/exp_lut.vh` 与调用源码的相邻关系。ROM 和相位表均内嵌在 Verilog 中，无需从录音重新生成。

## 短金标与验证边界

`candidate_summer_b_variety_c1i0/delivery_short/` 保存约 12 秒、60 BPM 的输入事件、认可伴奏事件、和弦时间线和待用于 TB 的向量。它们是事件数据，不含录音；未提供已验证的最新 RTL testbench。

`tools/compare_slim_vs_gold.py`（位于候选目录下）仅保留旧近似 slim 的独立 Python 比较，历史预期不匹配，不能验证当前恢复评分的 RTL。整理时只删除了该脚本未使用的私人工作区绝对路径；没有改评分算法。恢复版 Python 比较依赖的历史试听工程未打包，因此这里只附既有比较报告，无法直接复现该报告；下一步应针对随附最新 RTL 和金标完成事件 TB。

## 来源与许可注意

源码来自本地 E67 项目根 `s1_onset_diag_fix_v3_20261030/builds/e67_piano_cos_live_20261104`，分别取两个同名候选子目录及根 `tools` 下的三个构建脚本。上传整理只处理目录与非功能性路径，不改 RTL 算法。工程列出的文件（含基线两项禁用文件）和候选指数 LUT 均保留。

- `ip/gowin_adc.v` 是现有工程生成的必要 Gowin IP 包装，保留 Gowin copyright / All rights reserved。分发与使用受适用 Gowin 条款约束；未附带第三方工具程序。IP 头部原料号为 C2/I1，而工程目标为 C1/I0，后续需要核实其适用性。
- `piano_measured_rom.v` 头部保留 KW bass / V4 与 SHA 来源标记；当前整理范围内缺乏原始音色数据的完整作者、许可与生成过程证明。构建仅需内嵌 ROM。私库归档不构成对上游音色数据再分发权的确认，公开或扩大分发前应核实来源许可。
- 未添加 LICENSE；本副本不替用户或上游授予新许可。

本次整理未执行构建、仿真或任何 GitHub 操作。
