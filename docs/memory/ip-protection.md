---
name: ip-protection
description: 2026-12-08 AI 时代 IP 保护组合：版权/专利/商标/商业秘密/合同/技术取证，开放接口 + 认证扩生态
metadata:
  type: project
---

# IP 保护组合（2026-12-08 草案）

- **前提**：AI 复刻"功能"通常不构成版权侵权，复刻"代码表达"才构成；
  单一手段（闭源/许可证/专利）都不够。
- **组合**：版权护表达（闭源 EULA + canary/水印 + 软著登记）、专利护
  方法（选择性申请）、商标护品牌（RhetSim / RhetSim Certified）、商业
  秘密护数据（校准模型/golden/checker 语料/客户轨迹）、合同护训练与
  使用（禁竞品训练/替代开发）、技术手段取证（每客户水印、签名构建、
  SBOM、相似度扫描）。
- **生态边界**：开放接口规范/头文件/SDK/conformance 自测/参考组件；
  免费开发版运行时（可闭源）；收费认证/校准模型/企业功能/SLA。
- **当前状态**：三个仓库仍是 Apache-2.0；"闭源运行时 + 开放接口"是
  待决定略，已发布 Apache-2.0 版本不可追溯闭源，社区可 fork 最后
  开源版；若保留闭源选项，尽早明确 CLA vs DCO。
- **不是法律意见**；具体 EULA/专利/商标找律师。

**Why:** AI 降低实现成本，代码本身不再是护城河；可执行的是表达复制、
专利方法、商标混淆、商业秘密违约和合同违约。

**How to apply:** 以 `docs/ip-protection.md` 为准；任何许可证/闭源决策先
更新 strategy.md 和 licensing.md；贡献规则与 IP 归属先于大规模社区
贡献确定。

相关：[[licensing]]、[[strategy]]、[[ip-model]]、[[platform-model]]。
