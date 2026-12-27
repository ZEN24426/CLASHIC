package com.clashic.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.clashic.android.ClashicCoreRepository
import com.clashic.android.ProxyGroupItem
import kotlinx.coroutines.launch
import org.json.JSONObject

private val NavLabels = listOf("连接", "节点", "配置", "设置")

/** Breakpoints mirror ArkUI resolveBreakpoint(): sm < 600dp, md < 840dp, lg >= 840dp. */
@Composable
fun ClashicApp(
    repo: ClashicCoreRepository,
    onToggleVpn: (Boolean) -> Unit,
    onReloadCore: () -> Unit
) {
    val p = LocalClashicPalette.current
    var tab by remember { mutableIntStateOf(0) }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(p.canvas)
    ) {
        val wide = maxWidth >= 600.dp
        val large = maxWidth >= 840.dp
        val maxContent = if (large) 1080.dp else 780.dp
        val sideInsets = WindowInsets.displayCutout.union(WindowInsets.systemBars)
            .only(WindowInsetsSides.Horizontal)

        @Composable
        fun Content(modifier: Modifier) {
            Box(modifier = modifier, contentAlignment = Alignment.TopCenter) {
                Column(modifier = Modifier.fillMaxHeight().widthIn(max = maxContent).fillMaxWidth()) {
                    when (tab) {
                        0 -> HomeTab(repo, onToggleVpn)
                        1 -> NodesTab(repo)
                        2 -> ConfigTab(repo, onReloadCore)
                        3 -> SettingsTab(repo, onReloadCore)
                    }
                }
            }
        }

        if (!wide) {
            // sm: floating capsule bottom navigation
            Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top))) {
                Content(Modifier.fillMaxSize().padding(bottom = 80.dp + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()))
                Row(
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .windowInsetsPadding(WindowInsets.navigationBars)
                        .padding(horizontal = 16.dp, vertical = 12.dp)
                        .fillMaxWidth()
                        .height(56.dp)
                        .clip(RoundedCornerShape(ClashicRadii.Bar))
                        .background(p.cardStrong)
                        .border(1.dp, p.stroke, RoundedCornerShape(ClashicRadii.Bar))
                        .padding(4.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    NavLabels.forEachIndexed { i, label ->
                        val active = tab == i
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxHeight()
                                .clip(RoundedCornerShape(22.dp))
                                .background(if (active) p.brandSoft else Color.Transparent)
                                .clickable { tab = i },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                text = label,
                                fontSize = 13.sp,
                                fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
                                color = if (active) p.brand else p.inkSub
                            )
                        }
                    }
                }
            }
        } else {
            // md: compact 84dp rail; lg: 220dp expanded sidebar
            Row(Modifier.fillMaxSize().windowInsetsPadding(sideInsets)) {
                Column(
                    modifier = Modifier
                        .width(if (large) 220.dp else 84.dp)
                        .fillMaxHeight()
                        .windowInsetsPadding(WindowInsets.statusBars.union(WindowInsets.navigationBars).only(WindowInsetsSides.Vertical))
                        .padding(12.dp)
                        .clip(RoundedCornerShape(ClashicRadii.Card))
                        .background(p.cardStrong)
                        .border(1.dp, p.stroke, RoundedCornerShape(ClashicRadii.Card))
                        .verticalScroll(rememberScrollState())
                        .padding(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    if (large) {
                        Text("CLASHIC", color = p.brand, fontSize = 18.sp, fontWeight = FontWeight.Bold,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 10.dp).fillMaxWidth())
                    }
                    NavLabels.forEachIndexed { i, label ->
                        val active = tab == i
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp)
                                .clip(RoundedCornerShape(14.dp))
                                .background(if (active) p.brandSoft else Color.Transparent)
                                .clickable { tab = i }
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                            horizontalArrangement = if (large) Arrangement.spacedBy(10.dp, Alignment.Start) else Arrangement.Center,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Box(
                                modifier = Modifier.size(28.dp).clip(RoundedCornerShape(8.dp))
                                    .background(if (active) p.brand else p.card),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(label.take(1), color = if (active) p.brandText else p.inkSub,
                                    fontSize = 13.sp, fontWeight = FontWeight.Bold)
                            }
                            if (large) {
                                Text(label, fontSize = 14.sp,
                                    fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
                                    color = if (active) p.brand else p.inkSub)
                            }
                        }
                        if (!large) {
                            Text(label, fontSize = 11.sp, color = if (active) p.brand else p.inkMuted)
                        }
                    }
                }
                Content(
                    Modifier.weight(1f).fillMaxHeight()
                        .windowInsetsPadding(WindowInsets.statusBars.union(WindowInsets.navigationBars).only(WindowInsetsSides.Vertical))
                )
            }
        }
    }
}

@Composable
private fun HomeTab(repo: ClashicCoreRepository, onToggleVpn: (Boolean) -> Unit) {
    val p = LocalClashicPalette.current
    val running by repo.running.collectAsStateWithLifecycle()
    val ver by repo.coreVersion.collectAsStateWithLifecycle()
    val port by repo.mixedPort.collectAsStateWithLifecycle()
    val ctrl by repo.controllerAddr.collectAsStateWithLifecycle()
    val mode by repo.mode.collectAsStateWithLifecycle()
    val gen by repo.testGeneration.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Hero gradient card
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(ClashicRadii.Hero))
                .background(Brush.linearGradient(listOf(p.heroStart, p.heroEnd)))
                .padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Column {
                    Text("CLASHIC", color = Color.White, fontSize = 22.sp, fontWeight = FontWeight.Bold)
                    Text(if (running) "VPN 已连接 · TUN 直连" else "未连接", color = Color.White.copy(alpha = 0.85f), fontSize = 13.sp)
                }
                Switch(checked = running, onCheckedChange = { onToggleVpn(it) })
            }
            Text("端口 $port · 模式 ${mode.uppercase()}", color = Color.White.copy(alpha = 0.9f), fontSize = 12.sp)
        }

        if (err.isNotEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClashicRadii.Inner))
                    .background(p.errBg)
                    .padding(12.dp)
            ) {
                Text(err, color = p.err, fontSize = 12.sp)
            }
        }

        // 2x2 HomeStatusGrid (1:1 ArkUI v2)
        GlassCard {
            Text("运行状态与架构", color = p.ink, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                StatusTile(Modifier.weight(1f), "数据面内核", ver)
                StatusTile(Modifier.weight(1f), "控制面 / 端口", "$port / ${ctrl.substringAfterLast(':')}", p.brand)
            }
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                StatusTile(Modifier.weight(1f), "VPN 状态", if (running) "运行中" else "待机", if (running) p.ok else p.idle)
                StatusTile(Modifier.weight(1f), "模式 / 测速代际", "${mode.uppercase()} · #$gen")
            }
        }
    }
}

@Composable
private fun NodesTab(repo: ClashicCoreRepository) {
    val p = LocalClashicPalette.current
    val scope = rememberCoroutineScope()
    val groups by repo.groups.collectAsStateWithLifecycle()
    val delays by repo.nodeDelays.collectAsStateWithLifecycle()
    val types by repo.nodeTypes.collectAsStateWithLifecycle()
    var activeGroupName by remember { mutableStateOf("") }
    val activeGroup: ProxyGroupItem? = groups.firstOrNull { it.name == activeGroupName } ?: groups.firstOrNull()

    LaunchedEffect(Unit) { repo.refreshAll() }

    Column(modifier = Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        // Policy Group Pill Rail
        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            groups.forEach { g ->
                val selected = g.name == activeGroup?.name
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(ClashicRadii.Chip))
                        .background(if (selected) p.brand else p.card)
                        .border(1.dp, if (selected) p.brand else p.stroke, RoundedCornerShape(ClashicRadii.Chip))
                        .clickable { activeGroupName = g.name }
                        .padding(horizontal = 14.dp, vertical = 8.dp)
                ) {
                    Text(g.name, color = if (selected) p.brandText else p.inkSub, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                }
            }
        }

        if (activeGroup != null) {
            GlassCard {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                    Column(Modifier.weight(1f)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(activeGroup.type, color = p.brand, fontSize = 11.sp, fontWeight = FontWeight.Bold,
                                modifier = Modifier.clip(RoundedCornerShape(6.dp)).background(p.brandSoft).padding(horizontal = 6.dp, vertical = 2.dp))
                            Text("${activeGroup.all.size} 节点", color = p.inkMuted, fontSize = 11.sp)
                        }
                        Spacer(Modifier.height(4.dp))
                        Text("当前: ${activeGroup.now}", color = p.ink, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        TextButton(onClick = { repo.refreshAll() }) { Text("刷新", color = p.inkSub) }
                        TextButton(onClick = {
                            scope.launch { activeGroup.all.forEach { repo.testDelay(it) } }
                        }) { Text("测速", color = p.brand) }
                    }
                }
            }

            LazyColumn(modifier = Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items(activeGroup.all) { nodeName ->
                    val selected = nodeName == activeGroup.now
                    val d = delays[nodeName]
                    val delayColor = when {
                        d == null -> p.inkMuted
                        d < 150 -> p.ok
                        d < 350 -> p.warn
                        else -> p.err
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClashicRadii.Inner))
                            .background(if (selected) p.brandSoft else p.card)
                            .border(1.dp, if (selected) p.brand else p.stroke, RoundedCornerShape(ClashicRadii.Inner))
                            .clickable { scope.launch { repo.selectProxy(activeGroup.name, nodeName) } }
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(nodeName, color = p.ink, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(types[nodeName] ?: "", color = p.inkMuted, fontSize = 11.sp)
                        }
                        Text(if (d != null) "${d} ms" else "—", color = delayColor, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }
        } else {
            GlassCard { Text("暂无策略组，请先启动连接或在「配置」页拉取订阅。", color = p.inkSub, fontSize = 13.sp) }
        }
    }
}

@Composable
private fun ConfigTab(repo: ClashicCoreRepository, onReloadCore: () -> Unit) {
    val p = LocalClashicPalette.current
    val scope = rememberCoroutineScope()
    val savedSub by repo.subUrl.collectAsStateWithLifecycle()
    val savedCfg by repo.configText.collectAsStateWithLifecycle()
    var urlInput by remember(savedSub) { mutableStateOf(savedSub) }
    var yamlInput by remember(savedCfg) { mutableStateOf(savedCfg) }
    var tip by remember { mutableStateOf("") }

    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        GlassCard {
            Text("订阅链接", color = p.ink, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Spacer(Modifier.height(8.dp))
            OutlinedTextField(
                value = urlInput,
                onValueChange = { urlInput = it },
                placeholder = { Text("https://.../sub") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = {
                    scope.launch {
                        tip = "正在拉取订阅…"
                        val r = repo.fetchSubscription(urlInput)
                        tip = if (r.isSuccess) {
                            yamlInput = repo.configText.value
                            onReloadCore()
                            "已拉取并重载 (${r.getOrNull()} bytes)"
                        } else {
                            "失败: ${r.exceptionOrNull()?.message}"
                        }
                    }
                }) { Text("拉取订阅") }
                if (tip.isNotEmpty()) Text(tip, color = p.inkSub, fontSize = 12.sp)
            }
        }

        GlassCard {
            Text("YAML 配置（自动剥离 UTF-8 BOM）", color = p.ink, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Spacer(Modifier.height(8.dp))
            OutlinedTextField(
                value = yamlInput,
                onValueChange = { yamlInput = it },
                modifier = Modifier.fillMaxWidth().heightIn(min = 160.dp, max = 320.dp),
                textStyle = LocalTextStyle.current.copy(fontFamily = FontFamily.Monospace, fontSize = 12.sp)
            )
            Spacer(Modifier.height(8.dp))
            Button(onClick = {
                if (repo.saveConfig(yamlInput)) {
                    onReloadCore()
                    tip = "配置已保存并触发重载"
                }
            }) { Text("保存并重载") }
        }
    }
}

@Composable
private fun SettingsTab(repo: ClashicCoreRepository, onReloadCore: () -> Unit) {
    val p = LocalClashicPalette.current
    val scope = rememberCoroutineScope()
    val mode by repo.mode.collectAsStateWithLifecycle()
    val logLevel by repo.logLevel.collectAsStateWithLifecycle()
    val allowLan by repo.allowLan.collectAsStateWithLifecycle()
    val ipv6 by repo.ipv6.collectAsStateWithLifecycle()
    val notice by repo.statusNotice.collectAsStateWithLifecycle()

    LaunchedEffect(Unit) { repo.refreshAll() }

    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        GlassCard {
            Text("路由模式", color = p.ink, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Spacer(Modifier.height(8.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf("rule" to "规则", "global" to "全局", "direct" to "直连").forEach { (k, label) ->
                    val act = mode == k
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(ClashicRadii.Chip))
                            .background(if (act) p.brand else p.cardStrong)
                            .clickable { scope.launch { repo.patchConfig(JSONObject().put("mode", k)) } }
                            .padding(vertical = 10.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(label, color = if (act) p.brandText else p.inkSub, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }
        }

        GlassCard {
            Text("控制面开关", color = p.ink, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Spacer(Modifier.height(8.dp))
            Text("日志级别", color = p.inkSub, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                listOf("debug", "info", "warning", "error", "silent").forEach { lv ->
                    val act = logLevel == lv
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (act) p.brand else p.cardStrong)
                            .clickable { scope.launch { repo.patchConfig(JSONObject().put("log-level", lv)) } }
                            .padding(vertical = 6.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(lv.take(4), color = if (act) p.brandText else p.inkSub, fontSize = 11.sp)
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text("允许局域网连接 (allow-lan)", color = p.ink, fontSize = 13.sp)
                Switch(checked = allowLan, onCheckedChange = { scope.launch { repo.patchConfig(JSONObject().put("allow-lan", it)) } })
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text("IPv6 (ipv6)", color = p.ink, fontSize = 13.sp)
                Switch(checked = ipv6, onCheckedChange = { scope.launch { repo.patchConfig(JSONObject().put("ipv6", it)) } })
            }
        }

        GlassCard {
            Text("控制面操作", color = p.ink, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { repo.refreshAll() }) { Text("刷新状态") }
                OutlinedButton(onClick = onReloadCore) { Text("重载配置") }
            }
            if (notice.isNotEmpty()) {
                Spacer(Modifier.height(6.dp))
                Text(notice, color = p.inkSub, fontSize = 12.sp)
            }
        }
    }
}

@Composable
private fun GlassCard(content: @Composable ColumnScope.() -> Unit) {
    val p = LocalClashicPalette.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClashicRadii.Card))
            .background(p.card)
            .border(1.dp, p.stroke, RoundedCornerShape(ClashicRadii.Card))
            .padding(16.dp),
        content = content
    )
}

@Composable
private fun StatusTile(modifier: Modifier, label: String, value: String, valueColor: Color? = null) {
    val p = LocalClashicPalette.current
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(ClashicRadii.Inner))
            .background(p.cardStrong)
            .border(1.dp, p.stroke, RoundedCornerShape(ClashicRadii.Inner))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Text(label, color = p.inkMuted, fontSize = 11.sp)
        Text(value, color = valueColor ?: p.ink, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
