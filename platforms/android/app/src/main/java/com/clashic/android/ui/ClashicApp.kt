package com.clashic.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.PermanentDrawerSheet
import androidx.compose.material3.PermanentNavigationDrawer
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.clashic.android.ClashicCoreRepository
import com.clashic.android.ClashicNative
import com.clashic.android.ProxyGroupItem
import kotlinx.coroutines.launch
import org.json.JSONObject

private data class NavDestination(val label: String, val icon: ImageVector)

private val IconConnect: ImageVector by lazy {
    ImageVector.Builder("Connect", 24.dp, 24.dp, 24f, 24f).apply {
        path(
            fill = SolidColor(Color.Black),
            pathFillType = PathFillType.NonZero
        ) {
            moveTo(13f, 3f); lineTo(11f, 3f); lineTo(11f, 13f); lineTo(13f, 13f); close()
            moveTo(17.83f, 5.17f); lineTo(16.41f, 6.59f)
            curveTo(17.99f, 7.86f, 19f, 9.81f, 19f, 12f)
            curveTo(19f, 15.87f, 15.87f, 19f, 12f, 19f)
            curveTo(8.13f, 19f, 5f, 15.87f, 5f, 12f)
            curveTo(5f, 9.81f, 6.01f, 7.86f, 7.58f, 6.58f)
            lineTo(6.17f, 5.17f)
            curveTo(4.23f, 6.82f, 3f, 9.26f, 3f, 12f)
            curveTo(3f, 16.97f, 7.03f, 21f, 12f, 21f)
            curveTo(16.97f, 21f, 21f, 16.97f, 21f, 12f)
            curveTo(21f, 9.26f, 19.77f, 6.82f, 17.83f, 5.17f); close()
        }
    }.build()
}

private val IconNodes: ImageVector by lazy {
    ImageVector.Builder("Nodes", 24.dp, 24.dp, 24f, 24f).apply {
        path(fill = SolidColor(Color.Black)) {
            moveTo(4f, 6f); lineTo(20f, 6f); lineTo(20f, 8f); lineTo(4f, 8f); close()
            moveTo(4f, 11f); lineTo(20f, 11f); lineTo(20f, 13f); lineTo(4f, 13f); close()
            moveTo(4f, 16f); lineTo(14f, 16f); lineTo(14f, 18f); lineTo(4f, 18f); close()
        }
    }.build()
}

private val IconConfig: ImageVector by lazy {
    ImageVector.Builder("Config", 24.dp, 24.dp, 24f, 24f).apply {
        path(
            fill = SolidColor(Color.Black),
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round
        ) {
            moveTo(14f, 2f); lineTo(6f, 2f)
            curveTo(4.9f, 2f, 4f, 2.9f, 4f, 4f)
            lineTo(4f, 20f)
            curveTo(4f, 21.1f, 4.9f, 22f, 6f, 22f)
            lineTo(18f, 22f)
            curveTo(19.1f, 22f, 20f, 21.1f, 20f, 20f)
            lineTo(20f, 8f); close()
            moveTo(16f, 18f); lineTo(8f, 18f); lineTo(8f, 16f); lineTo(16f, 16f); close()
            moveTo(16f, 14f); lineTo(8f, 14f); lineTo(8f, 12f); lineTo(16f, 12f); close()
            moveTo(13f, 9f); lineTo(13f, 3.5f); lineTo(18.5f, 9f); close()
        }
    }.build()
}

private val IconSettings: ImageVector by lazy {
    ImageVector.Builder("Settings", 24.dp, 24.dp, 24f, 24f).apply {
        path(fill = SolidColor(Color.Black)) {
            moveTo(3f, 17f); lineTo(3f, 19f); lineTo(9f, 19f); lineTo(9f, 17f); close()
            moveTo(3f, 5f); lineTo(3f, 7f); lineTo(13f, 7f); lineTo(13f, 5f); close()
            moveTo(13f, 21f); lineTo(13f, 19f); lineTo(21f, 19f); lineTo(21f, 17f)
            lineTo(13f, 17f); lineTo(13f, 15f); lineTo(11f, 15f); lineTo(11f, 21f); close()
            moveTo(7f, 9f); lineTo(7f, 11f); lineTo(3f, 11f); lineTo(3f, 13f)
            lineTo(7f, 13f); lineTo(7f, 15f); lineTo(9f, 15f); lineTo(9f, 9f); close()
            moveTo(21f, 13f); lineTo(21f, 11f); lineTo(11f, 11f); lineTo(11f, 13f); close()
            moveTo(15f, 9f); lineTo(17f, 9f); lineTo(17f, 7f); lineTo(21f, 7f)
            lineTo(21f, 5f); lineTo(17f, 5f); lineTo(17f, 3f); lineTo(15f, 3f); close()
        }
    }.build()
}

private val NavDestinations = listOf(
    NavDestination("连接", IconConnect),
    NavDestination("节点", IconNodes),
    NavDestination("配置", IconConfig),
    NavDestination("设置", IconSettings)
)

@Composable
fun ClashicApp(
    repo: ClashicCoreRepository,
    onToggleVpn: (Boolean) -> Unit,
    onReloadCore: () -> String
) {
    var tab by remember { mutableIntStateOf(0) }

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val isMedium = maxWidth >= 600.dp && maxWidth < 840.dp
        val isExpanded = maxWidth >= 840.dp
        val maxContentWidth = if (isExpanded) 1080.dp else 780.dp

        @Composable
        fun PageContent(contentPadding: PaddingValues = PaddingValues(0.dp), modifier: Modifier = Modifier) {
            Box(
                modifier = modifier
                    .fillMaxSize()
                    .padding(contentPadding),
                contentAlignment = Alignment.TopCenter
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxHeight()
                        .widthIn(max = maxContentWidth)
                        .fillMaxWidth()
                ) {
                    when (tab) {
                        0 -> HomeTab(repo, onToggleVpn)
                        1 -> NodesTab(repo)
                        2 -> ConfigTab(repo, onReloadCore)
                        3 -> SettingsTab(repo, onReloadCore)
                    }
                }
            }
        }

        when {
            isExpanded -> {
                PermanentNavigationDrawer(
                    drawerContent = {
                        PermanentDrawerSheet(
                            modifier = Modifier.width(240.dp),
                            windowInsets = WindowInsets.safeDrawing.only(
                                WindowInsetsSides.Vertical + WindowInsetsSides.Start
                            )
                        ) {
                            Spacer(Modifier.height(16.dp))
                            Text(
                                text = "CLASHIC",
                                style = MaterialTheme.typography.titleLarge,
                                fontWeight = FontWeight.Bold,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.padding(horizontal = 24.dp, vertical = 12.dp)
                            )
                            HorizontalDivider(modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
                            NavDestinations.forEachIndexed { index, dest ->
                                NavigationDrawerItem(
                                    label = { Text(dest.label) },
                                    selected = tab == index,
                                    onClick = { tab = index },
                                    icon = { Icon(dest.icon, contentDescription = dest.label) },
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 2.dp)
                                )
                            }
                        }
                    }
                ) {
                    Scaffold(
                        contentWindowInsets = WindowInsets.safeDrawing.only(
                            WindowInsetsSides.Vertical + WindowInsetsSides.End
                        )
                    ) { innerPadding ->
                        PageContent(contentPadding = innerPadding)
                    }
                }
            }
            isMedium -> {
                Scaffold(
                    contentWindowInsets = WindowInsets.safeDrawing
                ) { innerPadding ->
                    Row(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(innerPadding)
                    ) {
                        NavigationRail(
                            windowInsets = WindowInsets(0, 0, 0, 0)
                        ) {
                            Spacer(Modifier.height(12.dp))
                            NavDestinations.forEachIndexed { index, dest ->
                                NavigationRailItem(
                                    selected = tab == index,
                                    onClick = { tab = index },
                                    icon = { Icon(dest.icon, contentDescription = dest.label) },
                                    label = { Text(dest.label) }
                                )
                            }
                        }
                        PageContent(modifier = Modifier.weight(1f))
                    }
                }
            }
            else -> {
                Scaffold(
                    contentWindowInsets = WindowInsets.statusBars
                        .union(WindowInsets.displayCutout)
                        .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal),
                    bottomBar = {
                        NavigationBar(
                            windowInsets = WindowInsets.navigationBars
                        ) {
                            NavDestinations.forEachIndexed { index, dest ->
                                NavigationBarItem(
                                    selected = tab == index,
                                    onClick = { tab = index },
                                    icon = { Icon(dest.icon, contentDescription = dest.label) },
                                    label = { Text(dest.label) }
                                )
                            }
                        }
                    }
                ) { innerPadding ->
                    PageContent(contentPadding = innerPadding)
                }
            }
        }
    }
}

@Composable
private fun ErrorBannerCard(error: String) {
    if (error.isEmpty()) return
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.errorContainer,
            contentColor = MaterialTheme.colorScheme.onErrorContainer
        )
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("错误 / 诊断", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
            Text(error, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun NoticeBannerCard(notice: String) {
    if (notice.isEmpty()) return
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.secondaryContainer,
            contentColor = MaterialTheme.colorScheme.onSecondaryContainer
        )
    ) {
        Text(
            text = notice,
            style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.padding(14.dp)
        )
    }
}

@Composable
private fun NativeLogsCard() {
    var expanded by remember { mutableStateOf(false) }
    var logs by remember { mutableStateOf(ClashicNative.getRecentLogs().takeLast(12)) }

    SectionCard {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("原生内核日志", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Row {
                if (expanded) {
                    TextButton(onClick = { logs = ClashicNative.getRecentLogs().takeLast(12) }) {
                        Text("刷新")
                    }
                }
                TextButton(onClick = {
                    if (!expanded) logs = ClashicNative.getRecentLogs().takeLast(12)
                    expanded = !expanded
                }) {
                    Text(if (expanded) "收起" else "展开")
                }
            }
        }
        if (expanded) {
            HorizontalDivider(modifier = Modifier.padding(vertical = 6.dp))
            if (logs.isEmpty()) {
                Text(
                    "暂无原生日志输出（启动连接后会采集最近 12 条）",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                Text(
                    text = logs.joinToString("\n"),
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@Composable
private fun HomeTab(repo: ClashicCoreRepository, onToggleVpn: (Boolean) -> Unit) {
    val running by repo.running.collectAsStateWithLifecycle()
    val starting by repo.starting.collectAsStateWithLifecycle()
    val ver by repo.coreVersion.collectAsStateWithLifecycle()
    val port by repo.mixedPort.collectAsStateWithLifecycle()
    val ctrl by repo.controllerAddr.collectAsStateWithLifecycle()
    val mode by repo.mode.collectAsStateWithLifecycle()
    val gen by repo.testGeneration.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()
    val notice by repo.statusNotice.collectAsStateWithLifecycle()
    val diag by repo.diagSummary.collectAsStateWithLifecycle()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        ElevatedCard(
            modifier = Modifier.fillMaxWidth(),
            colors = CardDefaults.elevatedCardColors(
                containerColor = if (running) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceVariant,
                contentColor = if (running) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant
            )
        ) {
            Column(
                modifier = Modifier.padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("CLASHIC", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                        Text(
                            text = when {
                                running -> "VPN 已连接 · TUN 直连"
                                starting -> "正在启动内核与 VPN…"
                                else -> "未连接"
                            },
                            style = MaterialTheme.typography.bodyMedium
                        )
                    }
                    Switch(
                        checked = running || starting,
                        enabled = !starting,
                        onCheckedChange = { onToggleVpn(it) }
                    )
                }
                Text(
                    text = "端口 $port · 模式 ${mode.uppercase()} · 控制面 $ctrl",
                    style = MaterialTheme.typography.bodySmall
                )
            }
        }

        ErrorBannerCard(err)
        if (err.isEmpty()) {
            NoticeBannerCard(notice)
        }

        SectionCard {
            Text("运行状态与架构", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                StatusTile(Modifier.weight(1f), "数据面内核", ver)
                StatusTile(Modifier.weight(1f), "控制面 / 端口", "$port / ${ctrl.substringAfterLast(':')}")
            }
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                StatusTile(
                    Modifier.weight(1f),
                    "VPN 状态",
                    when {
                        running -> "运行中"
                        starting -> "启动中"
                        else -> "待机"
                    }
                )
                StatusTile(Modifier.weight(1f), "模式 / 测速代际", "${mode.uppercase()} · #$gen")
            }
            if (diag.isNotEmpty()) {
                Spacer(Modifier.height(8.dp))
                Text(diag, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }

        NativeLogsCard()
    }
}

@Composable
private fun NodesTab(repo: ClashicCoreRepository) {
    val scope = rememberCoroutineScope()
    val groups by repo.groups.collectAsStateWithLifecycle()
    val delays by repo.nodeDelays.collectAsStateWithLifecycle()
    val types by repo.nodeTypes.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()
    val diag by repo.diagSummary.collectAsStateWithLifecycle()
    var activeGroupName by remember { mutableStateOf("") }
    val activeGroup: ProxyGroupItem? = groups.firstOrNull { it.name == activeGroupName } ?: groups.firstOrNull()

    LaunchedEffect(Unit) { repo.refreshAll() }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        ErrorBannerCard(err)

        if (groups.isNotEmpty()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                groups.forEach { g ->
                    FilterChip(
                        selected = g.name == activeGroup?.name,
                        onClick = { activeGroupName = g.name },
                        label = { Text(g.name) }
                    )
                }
            }
        }

        if (activeGroup != null) {
            SectionCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "${activeGroup.type} · ${activeGroup.all.size} 节点",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.primary
                        )
                        Text(
                            text = "当前: ${activeGroup.now}",
                            style = MaterialTheme.typography.bodyMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        TextButton(onClick = { repo.refreshAll() }) { Text("刷新") }
                        Button(onClick = {
                            scope.launch { activeGroup.all.forEach { repo.testDelay(it) } }
                        }) { Text("测速") }
                    }
                }
            }

            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(activeGroup.all) { nodeName ->
                    val selected = nodeName == activeGroup.now
                    val d = delays[nodeName]
                    val delayColor = when {
                        d == null -> MaterialTheme.colorScheme.onSurfaceVariant
                        d < 150 -> Color(0xFF2E7D32)
                        d < 350 -> Color(0xFFEF6C00)
                        else -> MaterialTheme.colorScheme.error
                    }
                    Card(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { scope.launch { repo.selectProxy(activeGroup.name, nodeName) } },
                        colors = CardDefaults.cardColors(
                            containerColor = if (selected) {
                                MaterialTheme.colorScheme.primaryContainer
                            } else {
                                MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f)
                            }
                        )
                    ) {
                        ListItem(
                            colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                            headlineContent = {
                                Text(nodeName, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            },
                            supportingContent = {
                                val t = types[nodeName].orEmpty()
                                if (t.isNotEmpty()) Text(t)
                            },
                            trailingContent = {
                                Text(
                                    text = if (d != null) "${d} ms" else "—",
                                    color = delayColor,
                                    fontWeight = FontWeight.Medium
                                )
                            }
                        )
                    }
                }
            }
        } else {
            SectionCard {
                Text("暂无策略组", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = diag.ifEmpty { "请先在「配置」页拉取/保存订阅，再在「连接」页打开连接后点击刷新。" },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(8.dp))
                OutlinedButton(onClick = { repo.refreshAll() }) { Text("重新拉取策略组") }
            }
        }
    }
}

@Composable
private fun ConfigTab(repo: ClashicCoreRepository, onReloadCore: () -> String) {
    val scope = rememberCoroutineScope()
    val savedSub by repo.subUrl.collectAsStateWithLifecycle()
    val savedCfg by repo.configText.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()
    val notice by repo.statusNotice.collectAsStateWithLifecycle()
    var urlInput by remember(savedSub) { mutableStateOf(savedSub) }
    var yamlInput by remember(savedCfg) { mutableStateOf(savedCfg) }
    var tip by remember { mutableStateOf("") }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        ErrorBannerCard(err)
        if (err.isEmpty() && tip.isEmpty()) {
            NoticeBannerCard(notice)
        }

        SectionCard {
            Text("订阅链接", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            OutlinedTextField(
                value = urlInput,
                onValueChange = { urlInput = it },
                placeholder = { Text("https://.../sub") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(8.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Button(onClick = {
                    scope.launch {
                        tip = "正在拉取订阅…"
                        val r = repo.fetchSubscription(urlInput)
                        tip = if (r.isSuccess) {
                            yamlInput = repo.configText.value
                            val reloadMsg = onReloadCore()
                            "已拉取 (${r.getOrNull()} bytes)：$reloadMsg"
                        } else {
                            "拉取失败: ${r.exceptionOrNull()?.message}"
                        }
                    }
                }) { Text("拉取订阅") }
            }
            if (tip.isNotEmpty()) {
                Spacer(Modifier.height(6.dp))
                Text(tip, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }

        SectionCard {
            Text("YAML 配置（自动剥离 UTF-8 BOM）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            OutlinedTextField(
                value = yamlInput,
                onValueChange = { yamlInput = it },
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 160.dp, max = 320.dp),
                textStyle = LocalTextStyle.current.copy(fontFamily = FontFamily.Monospace)
            )
            Spacer(Modifier.height(8.dp))
            Button(onClick = {
                if (repo.saveConfig(yamlInput)) {
                    yamlInput = repo.configText.value
                    tip = onReloadCore()
                } else {
                    tip = repo.lastError.value
                }
            }) { Text("保存并重载") }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsTab(repo: ClashicCoreRepository, onReloadCore: () -> String) {
    val scope = rememberCoroutineScope()
    val mode by repo.mode.collectAsStateWithLifecycle()
    val logLevel by repo.logLevel.collectAsStateWithLifecycle()
    val allowLan by repo.allowLan.collectAsStateWithLifecycle()
    val ipv6 by repo.ipv6.collectAsStateWithLifecycle()
    val notice by repo.statusNotice.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()

    LaunchedEffect(Unit) { repo.refreshAll() }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        ErrorBannerCard(err)

        SectionCard {
            Text("路由模式", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(10.dp))
            val modes = listOf("rule" to "规则", "global" to "全局", "direct" to "直连")
            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                modes.forEachIndexed { index, (key, label) ->
                    SegmentedButton(
                        selected = mode == key,
                        onClick = { scope.launch { repo.patchConfig(JSONObject().put("mode", key)) } },
                        shape = SegmentedButtonDefaults.itemShape(index = index, count = modes.size)
                    ) {
                        Text(label)
                    }
                }
            }
        }

        SectionCard {
            Text("控制面开关", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            Text("日志级别", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(6.dp))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                listOf("debug", "info", "warning", "error", "silent").forEach { lv ->
                    FilterChip(
                        selected = logLevel == lv,
                        onClick = { scope.launch { repo.patchConfig(JSONObject().put("log-level", lv)) } },
                        label = { Text(lv) }
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("允许局域网连接 (allow-lan)", style = MaterialTheme.typography.bodyMedium)
                Switch(
                    checked = allowLan,
                    onCheckedChange = { scope.launch { repo.patchConfig(JSONObject().put("allow-lan", it)) } }
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("IPv6 (ipv6)", style = MaterialTheme.typography.bodyMedium)
                Switch(
                    checked = ipv6,
                    onCheckedChange = { scope.launch { repo.patchConfig(JSONObject().put("ipv6", it)) } }
                )
            }
        }

        SectionCard {
            Text("控制面操作", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { repo.refreshAll() }) { Text("刷新状态") }
                OutlinedButton(onClick = { onReloadCore() }) { Text("重载配置") }
            }
            if (notice.isNotEmpty()) {
                Spacer(Modifier.height(8.dp))
                Text(notice, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }

        NativeLogsCard()
    }
}

@Composable
private fun SectionCard(content: @Composable ColumnScope.() -> Unit) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f))
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            content = content
        )
    }
}

@Composable
private fun StatusTile(modifier: Modifier, label: String, value: String) {
    Surface(
        modifier = modifier,
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surface,
        tonalElevation = 2.dp
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Text(label, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                text = value,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
