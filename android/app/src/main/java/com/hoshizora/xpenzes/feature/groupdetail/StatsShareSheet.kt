package com.hoshizora.xpenzes.feature.groupdetail

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** specs/group-summary.md rules 21-25: the picture, two switches, and the system share sheet. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun StatsShareSheet(data: GroupDetailData, summary: SpendingSummary, stats: GroupStats, home: Currency, onDismiss: () -> Unit) {
    var showNames by rememberSaveable { mutableStateOf(true) }
    var showAmounts by rememberSaveable { mutableStateOf(true) }
    var failed by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    val picture = rememberGraphicsLayer()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = XpenzesColors.surface) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp),
        ) {
            Text(str(R.string.share_stats), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.fillMaxWidth())
            val shape = RoundedCornerShape(Radii.xl)
            Column(Modifier.clip(shape).border(1.dp, XpenzesColors.border, shape).testTag("stats_share_preview")) {
                // Recorded as it is drawn, so the file is exactly the preview, scrolled out of view or not.
                Column(Modifier.drawWithContent {
                    picture.record { this@drawWithContent.drawContent() }
                    drawLayer(picture)
                }) { StatsPicture(StatsRecap.of(data, summary, stats, home, showNames, showAmounts)) }
            }
            ShareSwitch(str(R.string.show_names), "stats_share_names", showNames) { showNames = it }
            ShareSwitch(str(R.string.show_amounts), "stats_share_amounts", showAmounts) { showAmounts = it }
            if (failed) MessageText(str(R.string.could_not_create_the_picture), isError = true)
            PrimaryButton(str(R.string.share), "stats_share_send", {
                if (!busy) {
                    busy = true
                    failed = false
                    scope.launch {
                        try {
                            sharePicture(context, picture.toImageBitmap().asAndroidBitmap())
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            failed = true
                        } finally {
                            busy = false
                        }
                    }
                }
            })
        }
    }
}

@Composable
private fun ShareSwitch(label: String, tag: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        Text(label, color = XpenzesColors.text, modifier = Modifier.weight(1f))
        Switch(checked, onChange, colors = SwitchDefaults.colors(checkedTrackColor = XpenzesColors.accent), modifier = Modifier.testTag(tag))
    }
}

/** The picture itself. Ignores the phone's text size, so it always fits (rule 25). */
@Composable
private fun StatsPicture(recap: StatsRecap) = CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, 1f)) {
    Column(verticalArrangement = Arrangement.spacedBy(18.dp),
        modifier = Modifier.widthIn(max = 360.dp).fillMaxWidth().background(XpenzesColors.surfaceRaised).padding(24.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(recap.title, color = XpenzesColors.text, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 30.sp,
                lineHeight = 34.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(recap.dates, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (recap.total != null) Text(str(R.string.total_spent), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            Text(recap.total ?: recap.count, color = XpenzesColors.text, fontSize = 34.sp, lineHeight = 40.sp, fontWeight = FontWeight.SemiBold)
            if (recap.total != null) Text(listOfNotNull(recap.count, recap.perPerson).joinToString(" · "), color = XpenzesColors.text,
                style = MaterialTheme.typography.bodySmall)
        }
        if (recap.rows.isNotEmpty()) {
            HorizontalDivider(color = XpenzesColors.border)
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                recap.rows.forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(str(row.label), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1.3f))
                        Column(horizontalAlignment = Alignment.End, modifier = Modifier.weight(1.2f)) {
                            Text(row.value, color = XpenzesColors.text, fontWeight = FontWeight.Medium, textAlign = TextAlign.End,
                                maxLines = 2, overflow = TextOverflow.Ellipsis)
                            if (row.detail != null) Text(row.detail, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
            }
        }
        if (recap.categories.isNotEmpty()) {
            HorizontalDivider(color = XpenzesColors.border)
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                recap.categories.forEach { row ->
                    val c = ExpenseCategory.of(row.id)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("${c.emoji} ${c.label}", color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                        if (row.amount != null) Text(row.amount, color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall)
                        Text("${row.percent}%", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                            textAlign = TextAlign.End, modifier = Modifier.width(48.dp))
                    }
                }
            }
        }
        Text(str(R.string.made_with_xpenzes), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
    }
}

/** Writes to cache/exports and opens the system share sheet through the FileProvider, like the CSV export. */
private suspend fun sharePicture(context: Context, bitmap: Bitmap) {
    val file = withContext(Dispatchers.IO) {
        val dir = File(context.cacheDir, "exports").apply { mkdirs() }
        File(dir, "xpenzes-stats.png").also { f -> f.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) } }
    }
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
    val send = Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = ClipData.newRawUri(null, uri) // the share sheet's own preview
    context.startActivity(Intent.createChooser(send, null))
}
