---
name: licensing
description: "Apache-2.0; OpenFunTech is the umbrella community and copyright holder, HetWorld is the development community; LICENSE/NOTICE ship in every repo and release asset"
metadata:
  node_type: memory
  type: project
---

# 许可证与归属（2026-12-07）

- 三个第一方仓库（rhetsim、rhetsim-dev-platform、
  rhetsim-software-dev-platform）统一使用 Apache-2.0。
- OpenFunTech 是上层社区，也是版权持有人；HetWorld
  (https://github.com/hetworld) 是开发社区归属，不是另一个版权人。
- 每个仓库带完整的 Apache-2.0 `LICENSE` 与 `NOTICE`（产品名、版权、
  HetWorld 社区）。
- CLI/env/SDK 发布资产内嵌 `LICENSE`/`NOTICE`；manifest 在
  `license`/`licenses` 之外记录 `copyright` 与 `community`；OCI 镜像
  标签带 `org.opencontainers.image.licenses` 与
  `org.opencontainers.image.vendor`。

相关：[[ip-protection]]、[[strategy]]。
