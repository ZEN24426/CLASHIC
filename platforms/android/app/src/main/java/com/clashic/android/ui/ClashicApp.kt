package com.clashic.android.ui

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.material3.OutlinedCard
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
import androidx.compose.material3.TopAppBar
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
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.clashic.android.ClashicCoreRepository
import com.clashic.android.ClashicNative
import com.clashic.android.ClashicVpnService
import com.clashic.android.ProfileItem
import com.clashic.android.ProxyGroupItem
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private sealed interface SecondaryRoute {
    data object None : SecondaryRoute
    data class ProfileEditor(val profileId: String?) : SecondaryRoute
    data object KernelDiagnostics : SecondaryRoute
}

private data class NavDestination(val label: String, val icon: ImageVector)

private val IconConnect: ImageVector by lazy {
    ImageVector.Builder("Connect", 24.dp, 24.dp, 24f, 24f).apply {
        path(fill = SolidColor(Color.Black), pathFillType = PathFillType.NonZero) {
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
        path(fill = SolidColor(Color.Black), strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round) {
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

private val IconArrowBack: ImageVector by lazy {
    ImageVector.Builder("ArrowBack", 24.dp, 24.dp, 24f, 24f).apply {
        path(fill = SolidColor(Color.Black)) {
            moveTo(20f, 11f); lineTo(7.83f, 11f); lineTo(13.42f, 5.41f)
            lineTo(12f, 4f); lineTo(4f, 12f); lineTo(12f, 20f)
            lineTo(13.41f, 18.59f); lineTo(7.83f, 13f); lineTo(20f, 13f); close()
        }
    }.build()
}

private val IconAdd: ImageVector by lazy {
    ImageVector.Builder("Add", 24.dp, 24.dp, 24f, 24f).apply {
        path(fill = SolidColor(Color.Black)) {
            moveTo(19f, 13f); lineTo(13f, 13f); lineTo(13f, 19f); lineTo(11f, 19f)
            lineTo(11f, 13f); lineTo(5f, 13f); lineTo(5f, 11f); lineTo(11f, 11f)
            lineTo(11f, 5f); lineTo(13f, 5f); lineTo(13f, 11f); lineTo(19f, 11f); close()
        }
    }.build()
}

private val IconCheck: ImageVector by lazy {
    ImageVector.Builder("Check", 24.dp, 24.dp, 24f, 24f).apply {
        path(fill = SolidColor(Color.Black)) {
            moveTo(9f, 16.17f); lineTo(4.83f, 12f); lineTo(3.41f, 13.41f)
            lineTo(9f, 19f); lineTo(21f, 7f); lineTo(19.59f, 5.59f); close()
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
    notifPermissionGranted: Boolean,
    onRequestNotifPermission: () -> Unit,
    onToggleVpn: (Boolean) -> Unit,
    onReloadCore: () -> String
) {
    var tab by remember { mutableIntStateOf(0) }
    var secondaryRoute by remember { mutableStateOf<SecondaryRoute>(SecondaryRoute.None) }

    BackHandler(enabled = secondaryRoute != SecondaryRoute.None) {
        secondaryRoute = SecondaryRoute.None
    }

    val isSecondary = secondaryRoute != SecondaryRoute.None

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val isMedium = maxWidth >= 600.dp && maxWidth < 840.dp
        val isExpanded = maxWidth >= 840.dp
        val maxContentWidth = if (isExpanded) 1080.dp else 780.dp

        @Composable
        fun MainPane(contentPadding: PaddingValues = PaddingValues(0.dp), modifier: Modifier = Modifier) {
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
                    when (val route = secondaryRoute) {
                        is SecondaryRoute.ProfileEditor -> {
                            ProfileEditorScreen(
                                repo = repo,
                                profileId = route.profileId,
                                onBack = { secondaryRoute = SecondaryRoute.None },
                                onReloadCore = onReloadCore
                            )
                        }
                        SecondaryRoute.KernelDiagnostics -> {
                            KernelDiagnosticsScreen(
                                repo = repo,
                                onBack = { secondaryRoute = SecondaryRoute.None }
                            )
                        }
                        SecondaryRoute.None -> {
                            when (tab) {
                                0 -> HomeTab(
                                    repo = repo,
                                    onToggleVpn = onToggleVpn,
                                    onOpenDiagnostics = { secondaryRoute = SecondaryRoute.KernelDiagnostics }
                                )
                                1 -> NodesTab(repo)
                                2 -> ProfilesTab(
                                    repo = repo,
                                    onReloadCore = onReloadCore,
                                    onEditProfile = { id -> secondaryRoute = SecondaryRoute.ProfileEditor(id) },
                                    onAddProfile = { secondaryRoute = SecondaryRoute.ProfileEditor(null) }
                                )
                                3 -> SettingsTab(
                                    repo = repo,
                                    notifPermissionGranted = notifPermissionGranted,
                                    onRequestNotifPermission = onRequestNotifPermission,
                                    onReloadCore = onReloadCore,
                                    onOpenDiagnostics = { secondaryRoute = SecondaryRoute.KernelDiagnostics }
                                )
                            }
                        }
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
                                    onClick = {
                                        tab = index
                                        secondaryRoute = SecondaryRoute.None
                                    },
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
                        MainPane(contentPadding = innerPadding)
                    }
                }
            }
            isMedium -> {
                Scaffold(contentWindowInsets = WindowInsets.safeDrawing) { innerPadding ->
                    Row(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(innerPadding)
                    ) {
                        NavigationRail(windowInsets = WindowInsets(0, 0, 0, 0)) {
                            Spacer(Modifier.height(12.dp))
                            NavDestinations.forEachIndexed { index, dest ->
                                NavigationRailItem(
                                    selected = tab == index,
                                    onClick = {
                                        tab = index
                                        secondaryRoute = SecondaryRoute.None
                                    },
                                    icon = { Icon(dest.icon, contentDescription = dest.label) },
                                    label = { Text(dest.label) }
                                )
                            }
                        }
                        MainPane(modifier = Modifier.weight(1f))
                    }
                }
            }
            else -> {
                Scaffold(
                    contentWindowInsets = if (isSecondary) {
                        WindowInsets.safeDrawing
                    } else {
                        WindowInsets.statusBars
                            .union(WindowInsets.displayCutout)
                            .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
                    },
                    bottomBar = {
                        if (!isSecondary) {
                            NavigationBar(windowInsets = WindowInsets.navigationBars) {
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
                    }
                ) { innerPadding ->
                    MainPane(contentPadding = innerPadding)
                }
            }
        }
    }
}

@Composable
private fun ErrorBannerCard(
    error: String,
    onClick: (() -> Unit)? = null,
    onCopyRedacted: (() -> Unit)? = null
) {
    if (error.isEmpty()) return
    var copied by remember(error) { mutableStateOf(false) }
    val baseModifier = Modifier.fillMaxWidth()
    Card(
        modifier = if (onClick != null) baseModifier.clickable { onClick() } else baseModifier,
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.errorContainer,
            contentColor = MaterialTheme.colorScheme.onErrorContainer
        )
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("错误 / 诊断", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (onCopyRedacted != null) {
                        TextButton(
                            onClick = {
                                onCopyRedacted()
                                copied = true
                            },
                            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                            modifier = Modifier.heightIn(min = 28.dp)
                        ) {
                            Text(
                                text = if (copied) "已复制脱敏排障信息" else "复制脱敏排障",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onErrorContainer
                            )
                        }
                    }
                    if (onClick != null) {
                        Text("查看详情", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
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

private fun formatRate(bytesPerSec: Long): String {
    if (bytesPerSec <= 0L) return "0 B/s"
    val kb = 1024.0
    val mb = kb * 1024.0
    val gb = mb * 1024.0
    return when {
        bytesPerSec >= gb -> String.format(Locale.US, "%.2f GB/s", bytesPerSec / gb)
        bytesPerSec >= mb -> String.format(Locale.US, "%.2f MB/s", bytesPerSec / mb)
        bytesPerSec >= kb -> String.format(Locale.US, "%.1f KB/s", bytesPerSec / kb)
        else -> "$bytesPerSec B/s"
    }
}

private fun formatMemoryMb(bytes: Long): String {
    if (bytes <= 0L) return "—"
    return String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
}

@Composable
private fun HomeTab(
    repo: ClashicCoreRepository,
    onToggleVpn: (Boolean) -> Unit,
    onOpenDiagnostics: () -> Unit
) {
    val clipboard = LocalClipboardManager.current
    val running by repo.running.collectAsStateWithLifecycle()
    val starting by repo.starting.collectAsStateWithLifecycle()
    val coreVer by repo.coreVersion.collectAsStateWithLifecycle()
    val verInfo by repo.kernelVersionInfo.collectAsStateWithLifecycle()
    val currentIp by repo.currentIp.collectAsStateWithLifecycle()
    val upBps by repo.upBps.collectAsStateWithLifecycle()
    val downBps by repo.downBps.collectAsStateWithLifecycle()
    val privateDirtyBytes by repo.privateDirtyBytes.collectAsStateWithLifecycle()
    val pssBytes by repo.pssBytes.collectAsStateWithLifecycle()
    val kernelMemBytes by repo.kernelMemoryBytes.collectAsStateWithLifecycle()
    val kernelMemLimitBytes by repo.kernelMemoryLimitBytes.collectAsStateWithLifecycle()
    val memSource by repo.memorySource.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()
    val notice by repo.statusNotice.collectAsStateWithLifecycle()
    val hasAbnormalExit by repo.hasAbnormalExit.collectAsStateWithLifecycle()

    LaunchedEffect(Unit) { repo.refreshLocalMetrics() }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Card 1: Core switch + Current IP + 4 component versions
        ElevatedCard(
            modifier = Modifier.fillMaxWidth(),
            colors = CardDefaults.elevatedCardColors(
                containerColor = if (running) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceVariant,
                contentColor = if (running) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant
            )
        ) {
            Column(
                modifier = Modifier.padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("CLASHIC", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                        Text(
                            text = when {
                                running -> "已连接 · IP $currentIp"
                                starting -> "正在授权/启动 VPN…"
                                else -> "未连接 · $currentIp"
                            },
                            style = MaterialTheme.typography.bodyMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    Switch(
                        checked = running || starting,
                        enabled = !starting,
                        onCheckedChange = { onToggleVpn(it) }
                    )
                }

                HorizontalDivider(
                    color = (if (running) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant)
                        .copy(alpha = 0.16f)
                )

                val kernelReady = verInfo.isLoaded
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    VersionChip(Modifier.weight(1f), "CLASHIC", repo.appVersion)
                    VersionChip(
                        Modifier.weight(1f),
                        "mutsumi",
                        if (kernelReady) verInfo.mutsumi.ifBlank { coreVer } else "内核未运行"
                    )
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    VersionChip(
                        Modifier.weight(1f),
                        "mortis",
                        if (kernelReady) verInfo.mortis.ifBlank { coreVer } else "—"
                    )
                    VersionChip(
                        Modifier.weight(1f),
                        "raana",
                        if (kernelReady) verInfo.raanaClash.ifBlank { verInfo.raana.ifBlank { coreVer } } else "—"
                    )
                }
            }
        }

        // Conditional compact diagnostic banner (click -> KernelDiagnostics, button -> copy redacted)
        if (err.isNotEmpty()) {
            ErrorBannerCard(
                error = err,
                onClick = onOpenDiagnostics,
                onCopyRedacted = {
                    clipboard.setText(AnnotatedString(repo.buildRedactedDiagnosticBundle()))
                    repo.setNotice("已复制脱敏排障信息")
                }
            )
        } else if (hasAbnormalExit) {
            ErrorBannerCard(
                error = "检测到上次异常退出，点击查看崩溃黑匣子",
                onClick = onOpenDiagnostics,
                onCopyRedacted = {
                    clipboard.setText(AnnotatedString(repo.buildRedactedDiagnosticBundle()))
                    repo.setNotice("已复制脱敏排障信息")
                }
            )
        } else if (notice.isNotEmpty()) {
            NoticeBannerCard(notice)
        }

        // Card 2: Real-time Upload / Download Speed
        SectionCard {
            Text("实时速率", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                StatusTile(Modifier.weight(1f), "上传", formatRate(if (running) upBps else 0L))
                StatusTile(Modifier.weight(1f), "下载", formatRate(if (running) downBps else 0L))
            }
        }

        // Card 3: Real Kernel Memory / Exclusive Process Private Memory
        val displayMemBytes = when {
            running && kernelMemBytes > 0L -> kernelMemBytes
            privateDirtyBytes > 0L -> privateDirtyBytes
            else -> pssBytes
        }
        val memLabel = when {
            running && kernelMemBytes > 0L && kernelMemLimitBytes > 0L ->
                "内核内存 ${formatMemoryMb(kernelMemBytes)} / ${formatMemoryMb(kernelMemLimitBytes)} · 进程私有 ${formatMemoryMb(privateDirtyBytes)}"
            running && kernelMemBytes > 0L ->
                "内核内存 (mortis /memory) · 进程私有 ${formatMemoryMb(privateDirtyBytes)}"
            privateDirtyBytes > 0L ->
                "应用私有内存 ($memSource)"
            else ->
                "应用 PSS 内存 ($memSource)"
        }
        SectionCard {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("内存占用", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    Text(
                        text = memLabel,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Text(
                    text = formatMemoryMb(displayMemBytes),
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.primary
                )
            }
        }
    }
}

@Composable
private fun VersionChip(modifier: Modifier, name: String, version: String) {
    Column(modifier = modifier) {
        Text(
            text = name,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Text(
            text = version,
            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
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

            BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
                val columns = if (maxWidth >= 560.dp) 2 else 1
                val rows = activeGroup.all.chunked(columns)
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    items(rows) { rowNodes ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            rowNodes.forEach { nodeName ->
                                NodeSlimCard(
                                    modifier = Modifier.weight(1f),
                                    nodeName = nodeName,
                                    nodeType = types[nodeName].orEmpty(),
                                    delayMs = delays[nodeName],
                                    selected = nodeName == activeGroup.now,
                                    onClick = { scope.launch { repo.selectProxy(activeGroup.name, nodeName) } }
                                )
                            }
                            if (rowNodes.size < columns) {
                                Spacer(modifier = Modifier.weight(1f))
                            }
                        }
                    }
                }
            }
        } else {
            SectionCard {
                Text("暂无策略组", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = diag.ifEmpty { "请先在「配置」页切换或添加订阅，再在「连接」页打开连接后点击刷新。" },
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
private fun NodeSlimCard(
    modifier: Modifier,
    nodeName: String,
    nodeType: String,
    delayMs: Int?,
    selected: Boolean,
    onClick: () -> Unit
) {
    val delayColor = when {
        delayMs == null -> MaterialTheme.colorScheme.onSurfaceVariant
        delayMs < 150 -> Color(0xFF2E7D32)
        delayMs < 350 -> Color(0xFFEF6C00)
        else -> MaterialTheme.colorScheme.error
    }
    Card(
        modifier = modifier.clickable { onClick() },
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
                Text(
                    text = nodeName,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            },
            supportingContent = if (nodeType.isNotEmpty()) {
                {
                    Text(
                        text = nodeType,
                        style = MaterialTheme.typography.labelSmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            } else null,
            trailingContent = {
                Text(
                    text = if (delayMs != null) "${delayMs} ms" else "—",
                    style = MaterialTheme.typography.labelMedium,
                    color = delayColor,
                    fontWeight = FontWeight.Medium
                )
            }
        )
    }
}

private fun formatProfileTime(ts: Long): String {
    if (ts <= 0L) return "未知时间"
    return runCatching {
        SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()).format(Date(ts))
    }.getOrDefault("未知时间")
}

@Composable
private fun ProfilesTab(
    repo: ClashicCoreRepository,
    onReloadCore: () -> String,
    onEditProfile: (String) -> Unit,
    onAddProfile: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val profiles by repo.profiles.collectAsStateWithLifecycle()
    val activeId by repo.activeProfileId.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()
    val notice by repo.statusNotice.collectAsStateWithLifecycle()
    var updatingId by remember { mutableStateOf<String?>(null) }

    Box(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("配置", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                Text(
                    "${profiles.size} 个配置",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            ErrorBannerCard(err)
            if (err.isEmpty()) {
                NoticeBannerCard(notice)
            }

            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(bottom = 84.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(profiles, key = { it.id }) { item ->
                    val isActive = item.id == activeId
                    ProfileSwitchCard(
                        item = item,
                        isActive = isActive,
                        isUpdating = updatingId == item.id,
                        canDelete = profiles.size > 1,
                        onSelect = {
                            val r = repo.activateProfile(item.id)
                            if (r.isSuccess) {
                                val msg = onReloadCore()
                                repo.setNotice("已切换至「${item.name}」：$msg")
                            }
                        },
                        onUpdateSub = {
                            scope.launch {
                                updatingId = item.id
                                val res = repo.updateProfileSubscription(item.id)
                                updatingId = null
                                res.onSuccess { (bytes, wasActive) ->
                                    val tail = if (wasActive) onReloadCore() else "切换至此配置后生效"
                                    repo.setNotice("已更新「${item.name}」($bytes bytes)：$tail")
                                }
                            }
                        },
                        onEdit = { onEditProfile(item.id) },
                        onDelete = {
                            val res = repo.deleteProfile(item.id)
                            res.onSuccess { switched ->
                                if (switched) onReloadCore()
                            }
                        }
                    )
                }
            }
        }

        FloatingActionButton(
            onClick = onAddProfile,
            modifier = Modifier
                .align(Alignment.BottomEnd)
                .padding(16.dp)
        ) {
            Icon(IconAdd, contentDescription = "新增配置")
        }
    }
}

@Composable
private fun ProfileSwitchCard(
    item: ProfileItem,
    isActive: Boolean,
    isUpdating: Boolean,
    canDelete: Boolean,
    onSelect: () -> Unit,
    onUpdateSub: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit
) {
    val content: @Composable ColumnScope.() -> Unit = {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { onSelect() }
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = item.name,
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (isActive) {
                            AssistChip(
                                onClick = {},
                                label = { Text("当前") },
                                leadingIcon = {
                                    Icon(IconCheck, contentDescription = "当前激活")
                                }
                            )
                        }
                    }
                    Text(
                        text = "${if (item.type == "url") "远程订阅" else "本地配置"} · 更新于 ${formatProfileTime(item.updatedAt)}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    if (item.type == "url" && item.url.isNotEmpty()) {
                        Text(
                            text = item.url,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (item.type == "url" && item.url.isNotEmpty()) {
                    TextButton(enabled = !isUpdating, onClick = onUpdateSub) {
                        Text(if (isUpdating) "更新中…" else "更新订阅")
                    }
                }
                TextButton(onClick = onEdit) { Text("编辑") }
                TextButton(enabled = canDelete, onClick = onDelete) { Text("删除") }
            }
        }
    }

    if (isActive) {
        ElevatedCard(
            modifier = Modifier.fillMaxWidth(),
            colors = CardDefaults.elevatedCardColors(
                containerColor = MaterialTheme.colorScheme.primaryContainer,
                contentColor = MaterialTheme.colorScheme.onPrimaryContainer
            ),
            content = content
        )
    } else {
        OutlinedCard(
            modifier = Modifier.fillMaxWidth(),
            content = content
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ProfileEditorScreen(
    repo: ClashicCoreRepository,
    profileId: String?,
    onBack: () -> Unit,
    onReloadCore: () -> String
) {
    val scope = rememberCoroutineScope()
    val profiles by repo.profiles.collectAsStateWithLifecycle()
    val activeId by repo.activeProfileId.collectAsStateWithLifecycle()
    val existing = remember(profileId, profiles) { profiles.firstOrNull { it.id == profileId } }
    val isCreate = existing == null

    var nameInput by remember(existing?.id) { mutableStateOf(existing?.name ?: "") }
    var typeInput by remember(existing?.id) { mutableStateOf(existing?.type ?: "url") }
    var urlInput by remember(existing?.id) { mutableStateOf(existing?.url ?: "") }
    var yamlInput by remember(existing?.id) {
        mutableStateOf(
            if (existing != null) repo.readProfileYaml(existing.id) else repo.getDefaultYamlTemplate()
        )
    }
    var tip by remember { mutableStateOf("") }
    var fetching by remember { mutableStateOf(false) }

    fun doSaveAndReturn() {
        val activateNow = isCreate || existing?.id == activeId
        val res = repo.saveProfile(
            id = existing?.id,
            name = nameInput,
            type = typeInput,
            url = urlInput,
            yaml = yamlInput,
            activate = activateNow
        )
        res.onSuccess { saved ->
            if (activateNow || saved.id == activeId) {
                val reloadMsg = onReloadCore()
                repo.setNotice("已保存「${saved.name}」：$reloadMsg")
            } else {
                repo.setNotice("已保存「${saved.name}」")
            }
            onBack()
        }.onFailure {
            tip = repo.lastError.value.ifEmpty { "保存失败: ${it.message}" }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text(if (isCreate) "新增 / 导入配置" else "编辑配置") },
            navigationIcon = {
                IconButton(onClick = onBack) {
                    Icon(IconArrowBack, contentDescription = "返回")
                }
            },
            actions = {
                TextButton(onClick = { doSaveAndReturn() }) {
                    Text("保存")
                }
            }
        )

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (tip.isNotEmpty()) {
                NoticeBannerCard(tip)
            }

            OutlinedTextField(
                value = nameInput,
                onValueChange = { nameInput = it },
                label = { Text("配置名称") },
                placeholder = { Text(if (typeInput == "url") "例如：主力订阅" else "例如：本地配置") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )

            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                val types = listOf("url" to "远程订阅", "local" to "本地 YAML")
                types.forEachIndexed { index, (k, label) ->
                    SegmentedButton(
                        selected = typeInput == k,
                        onClick = { typeInput = k },
                        shape = SegmentedButtonDefaults.itemShape(index = index, count = types.size)
                    ) {
                        Text(label)
                    }
                }
            }

            if (typeInput == "url") {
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
                    Button(
                        enabled = !fetching,
                        onClick = {
                            scope.launch {
                                fetching = true
                                tip = "正在拉取订阅…"
                                val r = repo.fetchSubscriptionText(urlInput)
                                fetching = false
                                r.onSuccess { text ->
                                    yamlInput = text
                                    if (nameInput.isBlank()) nameInput = "远程订阅"
                                    tip = "拉取成功 (${text.toByteArray(Charsets.UTF_8).size} bytes)，检查后点击保存"
                                }.onFailure {
                                    tip = "拉取失败: ${it.message}"
                                }
                            }
                        }
                    ) {
                        Text(if (fetching) "拉取中…" else "拉取订阅内容")
                    }
                }
            }

            SectionCard {
                Text("YAML 内容（保存时自动规范化控制器与 BOM）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = yamlInput,
                    onValueChange = { yamlInput = it },
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 180.dp, max = 380.dp),
                    textStyle = LocalTextStyle.current.copy(fontFamily = FontFamily.Monospace)
                )
            }

            Button(
                onClick = { doSaveAndReturn() },
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(if (isCreate) "保存并设为当前配置" else "保存并应用")
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun KernelDiagnosticsScreen(
    repo: ClashicCoreRepository,
    onBack: () -> Unit
) {
    val clipboard = LocalClipboardManager.current
    val running by repo.running.collectAsStateWithLifecycle()
    val ver by repo.coreVersion.collectAsStateWithLifecycle()
    val verInfo by repo.kernelVersionInfo.collectAsStateWithLifecycle()
    val reportInfo by repo.raanaReport.collectAsStateWithLifecycle()
    val ctrl by repo.controllerAddr.collectAsStateWithLifecycle()
    val port by repo.mixedPort.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()
    val diag by repo.diagSummary.collectAsStateWithLifecycle()
    val trace by repo.startupTrace.collectAsStateWithLifecycle()
    val privateDirtyBytes by repo.privateDirtyBytes.collectAsStateWithLifecycle()
    val pssBytes by repo.pssBytes.collectAsStateWithLifecycle()
    val rssBytes by repo.memoryRssBytes.collectAsStateWithLifecycle()
    val kernelMemBytes by repo.kernelMemoryBytes.collectAsStateWithLifecycle()
    val memSource by repo.memorySource.collectAsStateWithLifecycle()
    val lastCrash by repo.lastCrashText.collectAsStateWithLifecycle()
    val lastDiskTrace by repo.lastDiskTraceText.collectAsStateWithLifecycle()
    val lastNativeStage by repo.lastNativeStageText.collectAsStateWithLifecycle()
    val exitReasons by repo.exitReasonsText.collectAsStateWithLifecycle()

    var statusJson by remember { mutableStateOf("") }
    var initErr by remember { mutableStateOf("") }
    var logs by remember { mutableStateOf<List<String>>(emptyList()) }
    var copiedTip by remember { mutableStateOf(false) }

    fun reloadDiag() {
        val sid = ClashicVpnService.sessionId
        repo.refreshLocalMetrics()
        repo.loadCrashArtifacts()
        repo.refreshDiagnosticsApis()
        statusJson = runCatching { ClashicNative.nativeStatusJson(sid) }.getOrElse { "读取失败: ${it.message}" }
        initErr = runCatching { ClashicNative.nativeLastInitError() }.getOrDefault("")
        logs = ClashicNative.getRecentLogs().takeLast(40)
    }

    val redactedPreview = remember(
        running, verInfo, reportInfo, err, initErr, lastNativeStage, lastDiskTrace, trace, ctrl, port
    ) {
        repo.buildRedactedDiagnosticBundle(initErr)
    }

    fun copyRedactedDiagnostics() {
        clipboard.setText(AnnotatedString(redactedPreview))
        repo.setNotice("已复制脱敏排障信息")
        copiedTip = true
    }

    LaunchedEffect(Unit) { reloadDiag() }

    Column(modifier = Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text("内核诊断与日志") },
            navigationIcon = {
                IconButton(onClick = onBack) {
                    Icon(IconArrowBack, contentDescription = "返回")
                }
            },
            actions = {
                TextButton(onClick = { copyRedactedDiagnostics() }) {
                    Text(if (copiedTip) "已复制脱敏" else "复制脱敏")
                }
                TextButton(onClick = {
                    copiedTip = false
                    reloadDiag()
                }) { Text("刷新") }
            }
        )

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = "CLASHIC ${repo.appVersion} · 构建指纹: ${com.clashic.android.BuildConfig.CLASHIC_BUILD_TAG}",
                style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                color = MaterialTheme.colorScheme.primary
            )

            Button(
                onClick = { copyRedactedDiagnostics() },
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(if (copiedTip) "已复制脱敏排障信息" else "一键复制脱敏排障信息")
            }

            SectionCard {
                Text("组件版本与能力 (GET /version)", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = if (verInfo.isLoaded) {
                        buildString {
                            val hostVer = verInfo.hostVersion.ifBlank { verInfo.version }
                            appendLine("内核: ${verInfo.version} (host=$hostVer, meta=${verInfo.meta})")
                            appendLine("mutsumi: ${verInfo.mutsumi.ifBlank { "—" }} · mortis: ${verInfo.mortis.ifBlank { "—" }}")
                            appendLine("raana_pal: ${verInfo.raanaPal.ifBlank { "—" }} · raana_clash: ${verInfo.raanaClash.ifBlank { verInfo.raana.ifBlank { "—" } }}")
                            append("快照 schema: ${verInfo.snapshotSchemaVersion?.toString() ?: "—"} · xhttp: ${verInfo.xhttpSupported?.toString() ?: "—"}")
                        }
                    } else {
                        "内核未运行"
                    },
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(8.dp))
                val geoScope = rememberCoroutineScope()
                var geoStatus by remember { mutableStateOf("") }
                var geoBusy by remember { mutableStateOf(false) }
                OutlinedButton(
                    onClick = {
                        geoBusy = true
                        geoStatus = "正在更新 Geo 数据库…"
                        geoScope.launch {
                            val r = repo.updateGeoDatabases()
                            geoBusy = false
                            geoStatus = if (r.isSuccess) "Geo 数据库更新成功" else "更新失败: ${r.exceptionOrNull()?.message}"
                        }
                    },
                    enabled = running && !geoBusy,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(if (geoBusy) "更新中…" else "更新 Geo 数据库 (POST /configs/geo)")
                }
                if (geoStatus.isNotEmpty()) {
                    Spacer(Modifier.height(4.dp))
                    Text(geoStatus, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }

            ConnectionsPanelCard(repo = repo, running = running)
            LiveLogsPanelCard(repo = repo, running = running)
            RuleMatchPanelCard(repo = repo, running = running)

            SectionCard {
                Text("订阅翻译报告 (GET /raana/report)", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                if (!reportInfo.loaded) {
                    Text(
                        text = if (running) "等待拉取翻译报告…" else "内核未运行",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                } else {
                    Text(
                        text = "节点: ${reportInfo.acceptedProxies}/${reportInfo.totalProxies} · 跳过 ${reportInfo.skippedProxies.size} · 剪枝组 ${reportInfo.prunedGroups.size} · 告警 ${reportInfo.warnings.size}",
                        style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace)
                    )
                    if (!reportInfo.hasIssues) {
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = "无跳过或告警",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    } else {
                        Spacer(Modifier.height(6.dp))
                        if (reportInfo.skippedProxies.isNotEmpty()) {
                            Text("跳过节点:", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                            reportInfo.skippedProxies.forEach { sp ->
                                val loc = if (sp.line > 0) "L${sp.line}" else "#${sp.index}"
                                Text(
                                    text = "[$loc] (${sp.type}) ${com.clashic.android.DiagnosticFormatter.redact(sp.name)} — ${com.clashic.android.DiagnosticFormatter.redact(sp.reason)}",
                                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                        if (reportInfo.prunedGroups.isNotEmpty()) {
                            Spacer(Modifier.height(4.dp))
                            Text("剪枝策略组:", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                            reportInfo.prunedGroups.forEach { pg ->
                                val fb = if (pg.fallbackDirect) " -> DIRECT" else ""
                                Text(
                                    text = "${com.clashic.android.DiagnosticFormatter.redact(pg.groupName)}: 移除 ${pg.removedProxies} 项$fb",
                                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                        if (reportInfo.warnings.isNotEmpty()) {
                            Spacer(Modifier.height(4.dp))
                            Text("告警:", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                            reportInfo.warnings.forEach { w ->
                                Text(
                                    text = "• ${com.clashic.android.DiagnosticFormatter.redact(w)}",
                                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }
            }

            SectionCard {
                Text("脱敏排障预览（粘贴前可自查）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = redactedPreview.take(2400),
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            SectionCard {
                Text("上次崩溃与退出记录（黑匣子）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = buildString {
                        appendLine("[ApplicationExitInfo]")
                        appendLine(exitReasons.ifEmpty { "无记录" })
                        if (lastCrash.isNotEmpty()) {
                            appendLine("\n[last_crash.log]")
                            appendLine(lastCrash.take(2400))
                        }
                        if (lastNativeStage.isNotEmpty()) {
                            appendLine("\n[last_native_stage.log]")
                            appendLine(lastNativeStage.takeLast(2000))
                        }
                        if (lastDiskTrace.isNotEmpty()) {
                            appendLine("\n[last_startup_trace.log]")
                            appendLine(lastDiskTrace.takeLast(2000))
                        }
                    }.trim(),
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            SectionCard {
                Text("启动轨迹（当前会话，最近 40 条）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = if (trace.isEmpty()) "暂无轨迹记录" else trace.joinToString("\n"),
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            ErrorBannerCard(
                error = err,
                onCopyRedacted = { copyRedactedDiagnostics() }
            )
            if (initErr.isNotEmpty()) {
                ErrorBannerCard(
                    error = "JNI 初始化错误: $initErr",
                    onCopyRedacted = { copyRedactedDiagnostics() }
                )
            }

            SectionCard {
                Text("运行时摘要", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "内核: $ver\nVPN: ${if (running) "运行中" else "未连接"} (sessionId=${ClashicVpnService.sessionId})\n端口: $port · 控制面: $ctrl\n内存 ($memSource): PrivateDirty=${formatMemoryMb(privateDirtyBytes)} | PSS=${formatMemoryMb(pssBytes)} | VmRSS=${formatMemoryMb(rssBytes)} | Kernel=${formatMemoryMb(kernelMemBytes)}\n状态: ${diag.ifEmpty { "无" }}",
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace)
                )
            }

            SectionCard {
                Text("mutsumi_cj_status_json", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = statusJson.ifEmpty { "{}" },
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            SectionCard {
                Text("最近原生日志（最多 40 条）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                Text(
                    text = if (logs.isEmpty()) "暂无日志输出" else logs.joinToString("\n"),
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsTab(
    repo: ClashicCoreRepository,
    notifPermissionGranted: Boolean,
    onRequestNotifPermission: () -> Unit,
    onReloadCore: () -> String,
    onOpenDiagnostics: () -> Unit
) {
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val mode by repo.mode.collectAsStateWithLifecycle()
    val logLevel by repo.logLevel.collectAsStateWithLifecycle()
    val allowLan by repo.allowLan.collectAsStateWithLifecycle()
    val ipv6 by repo.ipv6.collectAsStateWithLifecycle()
    val notice by repo.statusNotice.collectAsStateWithLifecycle()
    val err by repo.lastError.collectAsStateWithLifecycle()
    val verInfo by repo.kernelVersionInfo.collectAsStateWithLifecycle()
    val reportInfo by repo.raanaReport.collectAsStateWithLifecycle()

    LaunchedEffect(Unit) { repo.refreshAll() }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        ErrorBannerCard(
            error = err,
            onClick = onOpenDiagnostics,
            onCopyRedacted = {
                clipboard.setText(AnnotatedString(repo.buildRedactedDiagnosticBundle()))
                repo.setNotice("已复制脱敏排障信息")
            }
        )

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
            Text("通知权限", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(6.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = if (notifPermissionGranted) "已授予（可显示 VPN 状态栏通知）" else "未授予（独立于 VPN 权限，可按需开启）",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                if (!notifPermissionGranted) {
                    TextButton(onClick = onRequestNotifPermission) {
                        Text("授权通知")
                    }
                }
            }
        }

        SectionCard {
            Text("版本与订阅报告", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(6.dp))
            Text(
                text = buildString {
                    appendLine("CLASHIC ${repo.appVersion} (${com.clashic.android.BuildConfig.CLASHIC_BUILD_TAG})")
                    if (verInfo.isLoaded) {
                        appendLine("mutsumi ${verInfo.mutsumi.ifBlank { "—" }} · mortis ${verInfo.mortis.ifBlank { "—" }} · raana ${verInfo.raanaClash.ifBlank { verInfo.raana.ifBlank { "—" } }}")
                        appendLine("快照 schema v${verInfo.snapshotSchemaVersion?.toString() ?: "—"} · xhttp=${verInfo.xhttpSupported?.toString() ?: "—"}")
                    } else {
                        appendLine("内核未运行")
                    }
                    if (reportInfo.loaded) {
                        append(
                            if (reportInfo.hasIssues) {
                                "翻译报告: 跳过 ${reportInfo.skippedProxies.size} · 剪枝组 ${reportInfo.prunedGroups.size} · 告警 ${reportInfo.warnings.size}"
                            } else {
                                "翻译报告: 无跳过或告警 (${reportInfo.acceptedProxies}/${reportInfo.totalProxies})"
                            }
                        )
                    } else {
                        append("翻译报告: 暂无数据")
                    }
                },
                style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { repo.refreshAll() }) { Text("刷新状态") }
                OutlinedButton(onClick = { onReloadCore() }) { Text("重载配置") }
            }
            Spacer(Modifier.height(8.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                OutlinedButton(
                    onClick = onOpenDiagnostics,
                    modifier = Modifier.weight(1f)
                ) {
                    Text("诊断与日志")
                }
                OutlinedButton(
                    onClick = {
                        clipboard.setText(AnnotatedString(repo.buildRedactedDiagnosticBundle()))
                        repo.setNotice("已复制脱敏排障信息")
                    },
                    modifier = Modifier.weight(1f)
                ) {
                    Text("复制脱敏排障")
                }
            }
            if (notice.isNotEmpty()) {
                Spacer(Modifier.height(8.dp))
                Text(notice, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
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

@Composable
private fun ConnectionsPanelCard(repo: ClashicCoreRepository, running: Boolean) {
    val scope = rememberCoroutineScope()
    var expanded by remember { mutableStateOf(false) }
    var filter by remember { mutableStateOf("") }
    var status by remember { mutableStateOf("") }
    var snapshot by remember { mutableStateOf<com.clashic.android.ConnectionsSnapshot?>(null) }

    SectionCard {
        Row(
            modifier = Modifier.fillMaxWidth().clickable { expanded = !expanded },
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "连接管理 (/connections)" + (snapshot?.let { " · ${it.connections.size}" } ?: ""),
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold
            )
            Text(if (expanded) "收起" else "展开", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
        }
        if (expanded) {
            Spacer(Modifier.height(8.dp))
            snapshot?.let { s ->
                Text(
                    text = "总上传 ${formatMemoryMb(s.uploadTotal)} · 总下载 ${formatMemoryMb(s.downloadTotal)} · 活跃 ${s.connections.size}",
                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(6.dp))
            }
            OutlinedTextField(
                value = filter,
                onValueChange = { filter = it },
                label = { Text("按域名 / IP / 规则 / 策略筛选") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(6.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = {
                        scope.launch {
                            val r = repo.fetchConnections()
                            if (r.isSuccess) {
                                snapshot = r.getOrNull()
                                status = "已刷新"
                            } else {
                                status = "刷新失败: ${r.exceptionOrNull()?.message}"
                            }
                        }
                    },
                    enabled = running,
                    modifier = Modifier.weight(1f)
                ) { Text("刷新") }
                OutlinedButton(
                    onClick = {
                        scope.launch {
                            val r = repo.closeAllConnections()
                            status = if (r.isSuccess) "已清空全部连接" else "清空失败: ${r.exceptionOrNull()?.message}"
                            repo.fetchConnections().onSuccess { snapshot = it }
                        }
                    },
                    enabled = running,
                    modifier = Modifier.weight(1f)
                ) { Text("一键全清") }
            }
            if (status.isNotEmpty()) {
                Spacer(Modifier.height(4.dp))
                Text(status, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            val q = filter.trim().lowercase()
            val items = snapshot?.connections.orEmpty().filter { c ->
                q.isEmpty() ||
                    c.host.lowercase().contains(q) ||
                    c.destinationIp.lowercase().contains(q) ||
                    c.rule.lowercase().contains(q) ||
                    c.rulePayload.lowercase().contains(q) ||
                    c.chains.any { it.lowercase().contains(q) }
            }.take(50)
            Spacer(Modifier.height(6.dp))
            if (items.isEmpty()) {
                Text(
                    text = if (!running) "内核未运行" else "暂无匹配连接",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    items.forEach { c ->
                        val target = "${c.host.ifBlank { c.destinationIp }}:${c.destinationPort}"
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(target, style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(
                                    text = "${c.network}/${c.type} · ${c.rule}:${c.rulePayload} · ${c.chains.joinToString(" → ")}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            TextButton(
                                onClick = {
                                    scope.launch {
                                        val r = repo.closeConnection(c.id)
                                        status = if (r.isSuccess) "已断开 $target" else "断开失败: ${r.exceptionOrNull()?.message}"
                                        repo.fetchConnections().onSuccess { snapshot = it }
                                    }
                                },
                                enabled = running
                            ) { Text("断开") }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun LiveLogsPanelCard(repo: ClashicCoreRepository, running: Boolean) {
    val scope = rememberCoroutineScope()
    var expanded by remember { mutableStateOf(false) }
    var level by remember { mutableStateOf("info") }
    var autoRefresh by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf("") }
    var entries by remember { mutableStateOf<List<com.clashic.android.KernelLogEntry>>(emptyList()) }

    LaunchedEffect(expanded, autoRefresh, level, running) {
        if (expanded && autoRefresh && running) {
            while (true) {
                val r = repo.fetchLogs(level = level, maxLines = 50, readTimeoutMs = 1500)
                if (r.isSuccess) {
                    val snap = r.getOrThrow()
                    if (snap.entries.isNotEmpty()) {
                        entries = (entries + snap.entries).takeLast(200)
                        status = "已拉取 ${snap.entries.size} 条"
                    } else if (snap.windowOnly) {
                        status = "当前窗口暂无新日志"
                    }
                } else {
                    status = "拉取失败: ${r.exceptionOrNull()?.message}"
                }
                kotlinx.coroutines.delay(2000L)
            }
        }
    }

    SectionCard {
        Row(
            modifier = Modifier.fillMaxWidth().clickable { expanded = !expanded },
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "实时日志 (/logs) · ${entries.size}",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold
            )
            Text(if (expanded) "收起" else "展开", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
        }
        if (expanded) {
            Spacer(Modifier.height(8.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                listOf("debug", "info", "warning", "error").forEach { lv ->
                    FilterChip(
                        selected = level == lv,
                        onClick = { level = lv },
                        label = { Text(lv, style = MaterialTheme.typography.labelSmall) }
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                OutlinedButton(
                    onClick = {
                        scope.launch {
                            val r = repo.fetchLogs(level = level, maxLines = 50, readTimeoutMs = 1500)
                            if (r.isSuccess) {
                                val snap = r.getOrThrow()
                                if (snap.entries.isNotEmpty()) {
                                    entries = (entries + snap.entries).takeLast(200)
                                    status = "已拉取 ${snap.entries.size} 条"
                                } else {
                                    status = "当前窗口暂无新日志"
                                }
                            } else {
                                status = "拉取失败: ${r.exceptionOrNull()?.message}"
                            }
                        }
                    },
                    enabled = running
                ) { Text("拉取") }
                TextButton(onClick = { entries = emptyList(); status = "已清空" }) { Text("清空") }
                Spacer(Modifier.weight(1f))
                Text("自动", style = MaterialTheme.typography.labelSmall)
                Switch(checked = autoRefresh, onCheckedChange = { autoRefresh = it })
            }
            if (status.isNotEmpty()) {
                Spacer(Modifier.height(4.dp))
                Text(status, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (entries.isNotEmpty()) {
                Spacer(Modifier.height(6.dp))
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    entries.takeLast(50).forEach { e ->
                        Text(
                            text = "[${e.level}] ${e.time} ${e.payload}",
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun RuleMatchPanelCard(repo: ClashicCoreRepository, running: Boolean) {
    val scope = rememberCoroutineScope()
    var expanded by remember { mutableStateOf(false) }
    var host by remember { mutableStateOf("") }
    var portText by remember { mutableStateOf("443") }
    var network by remember { mutableStateOf("tcp") }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf("") }
    var result by remember { mutableStateOf<com.clashic.android.RuleMatchResult?>(null) }

    SectionCard {
        Row(
            modifier = Modifier.fillMaxWidth().clickable { expanded = !expanded },
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "规则命中干跑诊断 (POST /rules/match)",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold
            )
            Text(if (expanded) "收起" else "展开", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
        }
        if (expanded) {
            Spacer(Modifier.height(8.dp))
            OutlinedTextField(
                value = host,
                onValueChange = { host = it },
                label = { Text("域名或目标 Host") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(6.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                OutlinedTextField(
                    value = portText,
                    onValueChange = { portText = it.filter(Char::isDigit).take(5) },
                    label = { Text("端口") },
                    singleLine = true,
                    modifier = Modifier.weight(1f)
                )
                FilterChip(selected = network == "tcp", onClick = { network = "tcp" }, label = { Text("TCP") })
                FilterChip(selected = network == "udp", onClick = { network = "udp" }, label = { Text("UDP") })
            }
            Spacer(Modifier.height(8.dp))
            Button(
                onClick = {
                    val p = portText.toIntOrNull() ?: -1
                    busy = true
                    errorText = ""
                    scope.launch {
                        val r = repo.matchRule(host = host, dstPort = p, network = network)
                        busy = false
                        if (r.isSuccess) {
                            result = r.getOrNull()
                        } else {
                            result = null
                            errorText = r.exceptionOrNull()?.message ?: "匹配失败"
                        }
                    }
                },
                enabled = running && !busy,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(if (busy) "检测中…" else "测试命中")
            }
            if (errorText.isNotEmpty()) {
                Spacer(Modifier.height(4.dp))
                Text(errorText, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error)
            }
            result?.let { m ->
                Spacer(Modifier.height(6.dp))
                Text(
                    text = buildString {
                        appendLine("mode=${m.mode} · matched=${m.matched}")
                        appendLine("rule=${m.ruleType}: ${m.rulePayload}")
                        appendLine("adapter=${m.adapter}")
                        append("chain=${m.chain.joinToString(" → ")}")
                    },
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}
