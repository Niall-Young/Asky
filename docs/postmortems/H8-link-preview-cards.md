# H8 — Link Preview Cards, Social Avatars & SSRF Proxy Boundaries

- **Hotspot ID**: `H8-link-preview-cards`
- **Historical Fix Commits**: `cdfc3a4f`, `6315d4bb`, `2d7483a9`, `1eb53f56`, `583e989e`, `de4f1f93`, `7e5e9f6e`
- **Affected Paths**: `App/Sources/ChatLinkCard.swift`, `App/Sources/ChatLinkService*`, `Packages/KulaCore/Sources/ToolService/PublicFetchPolicy.swift`

## 故障现象（Symptoms）
1. 长对话滚动或低内存位图回收时，链接预览卡片发生封面/头像高度伸缩抖动，导致聊天时间线滚动锚点回跳。
2. 微博/社交帖子大响应被提前截断丢失作者头像，或遇到访客拦截页污染卡片标题。
3. 链接卡片悬停变色违背平面卡片规范；或系统代理开启时错误放行直连路径或私网 IP 字面量。

## 引爆根因（Root Cause & Blast Chain）
1. **位图回收连带丢失尺寸元数据**：缓存驱逐位图时同步清空了已测量的宽高比，再次进入视口时卡片高度从 0 跳回实际高度。
2. **代理路由与地址段校验耦合过宽**：全局代理开关放行了本应走 `.direct` 路由的私有/合成网段。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 位图内存回收必须保留封面与头像的宽高比元数据，确保卡片滚动零高度跳动。
- [ ] `PublicFetchPolicy.shared` 仅在目标 URL 的 `.proxy` 路由放行 fake-IP DNS 应答（`198.18.0.0/15`、`100.64.0.0/10`）；`.direct` 路由与 IP 字面量一律拒绝；双路由始终拒绝 loopback、link-local、unspecified、multicast、ULA 与 RFC1918 地址。
- [ ] 保持链接卡片无悬停变色与无按压缩放（E9）。

## 必跑验证命令（Verification）
```sh
(cd Packages/KulaCore && swift test --filter PublicFetchPolicy)
python3 App/Tests/run-agent-reply-regression.py
```
