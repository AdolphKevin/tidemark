---
title: "通达信行情握手只发前两个包"
scope: ["self:Sources/TidemarkCore/Tdx.swift", "self:Sources/Tidemark/TdxClient.swift"]
source: ["https://github.com/AdolphKevin/tidemark/commit/c379bb1750de8e12aaeb3c71c679910493e81507", "https://github.com/jiangtaovan/tdxrs/issues/15"]
verified: {"self": {"commit": "c379bb1750de8e12aaeb3c71c679910493e81507", "date": "2026-12-08"}}
guards: ["self:Tests/TidemarkCoreTests/TdxTests.swift#handshakeIsTwoPackets", "self:Tests/TidemarkCoreTests/TdxTests.swift#quoteRequestBytes"]
tags: ["通达信", "握手", "行情返回空", "pytdx", "880003"]
symbols: ["TdxProtocol.handshake", "TdxClient"]
---
# 通达信行情握手只发前两个包

现象：照 pytdx 的 `setup()` 连续发三个握手包后，连接、证券数量、证券列表都正常，但行情请求（0x053e）回包只有 4 个字节、只数为 0，日 K 线请求（0x052d）回包只有 2 个字节。换了 6 台公开服务器都一样，不是某台服务器坏了。

根因：第三个握手包（命令 0x0fdb）发出后，服务器收回这条连接的行情权限；静态数据照给，行情类请求一律返回空。只发前两个握手包（0x000d 的 01、02）就能正常取到行情和 K 线。

修复与防护：`TdxProtocol.handshake` 只含两个包，`TdxClient` 每次新连接都按它握手。测试 `handshakeIsTwoPackets` 锁定握手内容，`quoteRequestBytes` 锁定和服务器实际接受的行情请求逐字节一致。

发现方法：用脚本逐条发命令看回包长度——静态数据命令正常、行情类命令全空，说明协议格式没错、是权限问题；再按第三方库的同类问题（tdxrs Issue #15）去掉第三个握手包验证。

适用条件：所有经通达信公开行情服务器（TCP 7709）取行情的代码。参照 pytdx 或其他开源实现补充新命令时，握手部分不要照抄三个包。服务器再次调整导致行情返回空时，先对比静态数据命令和行情命令的回包，判断是权限还是格式问题。
