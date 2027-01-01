package com.hoshizora.xpenzes.feature.receipt

import com.hoshizora.xpenzes.ui.components.exposeTestTags
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import androidx.core.graphics.scale
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMember
import com.hoshizora.xpenzes.feature.addexpense.ExtraUnits
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.math.BigDecimal
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.comments.memberFirstName

/** What the scanner hands to Add Expense (spec rule 8). */
data class ReceiptScanResult(val merchant: String, val currency: Currency, val total: BigDecimal, val shares: Map<String, BigDecimal>, val photoJpeg: ByteArray?)

/** On-device OCR (spec rule 2): ML Kit, Latin and Japanese; [ReceiptLogic.pickText] chooses. */
object ReceiptOcr {
    private suspend fun lines(image: InputImage, japanese: Boolean): List<OcrLine> {
        val recognizer = TextRecognition.getClient(if (japanese) JapaneseTextRecognizerOptions.Builder().build() else TextRecognizerOptions.DEFAULT_OPTIONS)
        try {
            val result = recognizer.process(image).await()
            return result.textBlocks.flatMap { it.lines }.map { l ->
                val b = l.boundingBox
                OcrLine(l.text, b?.left?.toDouble(), b?.top?.toDouble(), b?.height()?.toDouble())
            }
        } finally { recognizer.close() }
    }

    suspend fun text(bitmap: Bitmap): String {
        val image = InputImage.fromBitmap(bitmap, 0)
        val latin = ReceiptLogic.rows(lines(image, japanese = false))
        val japanese = ReceiptLogic.rows(lines(image, japanese = true))
        return ReceiptLogic.pickText(latin, japanese)
    }
}

/** Long side in pixels: sharp enough to read, without holding a 50 or 200 megapixel photo in memory. */
private const val MAX_SCAN_SIDE = 4000

private suspend fun loadBitmap(context: Context, uri: Uri): Bitmap = withContext(Dispatchers.IO) {
    if (Build.VERSION.SDK_INT >= 28) {
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { d, info, _ ->
            d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val longSide = maxOf(info.size.width, info.size.height)
            if (longSide > MAX_SCAN_SIDE) {
                val scale = MAX_SCAN_SIDE.toFloat() / longSide
                d.setTargetSize((info.size.width * scale).toInt().coerceAtLeast(1), (info.size.height * scale).toInt().coerceAtLeast(1))
            }
        }
    } else {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        context.contentResolver.openInputStream(uri).use { BitmapFactory.decodeStream(it, null, bounds) }
        val options = BitmapFactory.Options().apply {
            inSampleSize = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / inSampleSize > MAX_SCAN_SIDE) inSampleSize *= 2
        }
        context.contentResolver.openInputStream(uri).use { BitmapFactory.decodeStream(it, null, options) } ?: error("Not an image")
    }
}

/** At most 2000 px on the long side, JPEG quality 70 (legacy kept uploads small). */
private fun Bitmap.receiptJpeg(): ByteArray {
    val scale = minOf(1f, 2000f / maxOf(width, height))
    val resized = if (scale < 1f) scale((width * scale).toInt().coerceAtLeast(1), (height * scale).toInt().coerceAtLeast(1)) else this
    return ByteArrayOutputStream().also { resized.compress(Bitmap.CompressFormat.JPEG, 70, it) }.toByteArray()
}

@Composable
fun ReceiptScannerDialog(members: List<ExpenseMember>, me: String?, extraUnits: ExtraUnits, onDone: (ReceiptScanResult) -> Unit, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var step by remember { mutableStateOf("choose") }
    var pasted by remember { mutableStateOf("") }
    var showPaste by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Pair<String, String>?>(null) }
    var merchant by remember { mutableStateOf("") }
    var currency by remember { mutableStateOf(Currency.USD) }
    val items = remember { mutableStateListOf<ReceiptItem>() }
    val priceTexts = remember { mutableStateMapOf<String, String>() }
    var tax by remember { mutableStateOf("") }
    var tip by remember { mutableStateOf("") }
    var equalExtras by remember { mutableStateOf(false) }
    var photo by remember { mutableStateOf<Bitmap?>(null) }
    var finishing by remember { mutableStateOf(false) }
    val amountKeyboard = if (currency.decimals == 0) KeyboardType.Number else KeyboardType.Decimal
    val noText = str(R.string.could_not_detect_any_readable_text_on_the_receipt_try_a_clea)

    fun load(text: String, bitmap: Bitmap?) {
        val parsed = ReceiptLogic.parse(text)
        if (parsed.items.isEmpty() && parsed.total.signum() <= 0) {
            step = "choose"
            alert = str(R.string.nothing_found) to (if (text.isBlank()) noText else str(R.string.the_text_was_read_but_no_prices_were_found_take_a_straight_c))
            return
        }
        merchant = parsed.merchant; currency = parsed.currency
        items.clear(); priceTexts.clear()
        // Default: everything assigned to me, so a solo receipt needs no taps.
        parsed.items.forEach { items += it.copy(assigned = listOfNotNull(me)); priceTexts[it.id] = ExpenseMath.text(it.price, parsed.currency) }
        tax = ExpenseMath.text(parsed.tax, parsed.currency); tip = ExpenseMath.text(parsed.tip, parsed.currency)
        photo = bitmap
        step = "review"
    }
    fun read(uri: Uri) {
        step = "reading"
        scope.launch {
            // Parsing is inside too: whatever a photo contains must end in the message, never in a crash.
            runCatching { val bmp = loadBitmap(context, uri); load(ReceiptOcr.text(bmp), bmp) }
                .onFailure { step = "choose"; alert = str(R.string.couldnt_read_receipt) to noText }
        }
    }

    val pickPhoto = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> uri?.let(::read) }
    val cameraFile = remember { File(context.cacheDir, "camera").apply { mkdirs() }.let { File(it, "receipt.jpg") } }
    val cameraUri = remember { FileProvider.getUriForFile(context, "${context.packageName}.files", cameraFile) }
    val takePhoto = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok -> if (ok) read(cameraUri) }
    val askCamera = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        // Rule 1: a denied camera gets a clear message.
        if (granted) takePhoto.launch(cameraUri) else alert = str(R.string.camera_access_needed) to str(R.string.allow_camera_access_in_settings_to_photograph_receipts)
    }

    fun nonNegative(text: String?) = Money.parseInput(text)?.takeIf { it.signum() > 0 } ?: BigDecimal.ZERO
    fun current() = items.map { it.copy(price = nonNegative(priceTexts[it.id])) }
    fun split() = ReceiptLogic.split(current(), nonNegative(tax), nonNegative(tip),
        if (equalExtras) ReceiptLogic.ExtraDistribution.EQUAL else ReceiptLogic.ExtraDistribution.PROPORTIONAL, currency,
        extraUnits.turnOrder(members.map { it.id }, currency))
    fun name(id: String) = if (id == me) str(R.string.you) else members.firstOrNull { it.id == id }?.displayName ?: str(R.string.someone)

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().exposeTestTags().background(XpenzesColors.background).imePadding().testTag("receipt_scanner")) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(4.dp)) {
                IconButton(onClick = onDismiss) { Icon(Icons.Filled.Close, str(R.string.cancel), tint = XpenzesColors.text) }
                Text(str(R.string.scan_receipt), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 24.sp, color = XpenzesColors.text)
            }
            Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp)) {
                when (step) {
                    "reading" -> Box(Modifier.fillMaxWidth().padding(40.dp), contentAlignment = Alignment.Center) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            CircularProgressIndicator(color = XpenzesColors.accent)
                            Text(str(R.string.reading_the_receipt), color = XpenzesColors.textMuted, modifier = Modifier.padding(top = 12.dp))
                        }
                    }
                    "choose" -> {
                        Text(str(R.string.read_a_receipt_on_this_device_then_assign_items_to_people), color = XpenzesColors.textMuted, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
                        PrimaryButton(str(R.string.take_photo), "receipt_take_photo_button", { askCamera.launch(android.Manifest.permission.CAMERA) })
                        TextButton(onClick = { pickPhoto.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                            modifier = Modifier.fillMaxWidth().testTag("receipt_choose_photo_button")) { Text(str(R.string.choose_photo), color = XpenzesColors.accent) }
                        TextButton(onClick = { showPaste = !showPaste }, modifier = Modifier.fillMaxWidth().testTag("receipt_enter_text_button")) {
                            Text(str(R.string.type_or_paste_receipt_text), color = XpenzesColors.accent)
                        }
                        if (showPaste) {
                            OutlinedTextField(pasted, { pasted = it }, minLines = 6, textStyle = TextStyle(color = XpenzesColors.text),
                                modifier = Modifier.fillMaxWidth().heightIn(min = 160.dp).testTag("receipt_text_field"))
                            PrimaryButton(str(R.string.read_text), "receipt_read_text_button", { load(pasted, null) })
                        }
                    }
                    else -> {
                        XTextField(merchant, { merchant = it }, str(R.string.merchant), "receipt_merchant_field")
                        Text(str(R.string.items), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
                        items.forEachIndexed { index, item ->
                            Column(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(12.dp).testTag("receipt_item_row_$index"),
                                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    BasicTextField(item.name, { items[index] = item.copy(name = it) }, textStyle = TextStyle(color = XpenzesColors.text),
                                        cursorBrush = SolidColor(XpenzesColors.accent), modifier = Modifier.weight(1f).testTag("receipt_item_name_$index"))
                                    BasicTextField(priceTexts[item.id] ?: "", { priceTexts[item.id] = it }, textStyle = TextStyle(color = XpenzesColors.text, textAlign = TextAlign.End),
                                        keyboardOptions = KeyboardOptions(keyboardType = amountKeyboard), singleLine = true,
                                        cursorBrush = SolidColor(XpenzesColors.accent), modifier = Modifier.width(80.dp).testTag("receipt_item_price_$index"))
                                    IconButton(onClick = { items.removeAt(index) }) { Icon(Icons.Filled.Close, str(R.string.remove_item), tint = XpenzesColors.danger) }
                                }
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                                    members.forEach { m ->
                                        val on = m.id in item.assigned
                                        Text(if (m.id == me) str(R.string.you) else memberFirstName(m.fullName).orEmpty(), style = MaterialTheme.typography.bodySmall,
                                            color = if (on) XpenzesColors.background else XpenzesColors.text,
                                            modifier = Modifier.background(if (on) XpenzesColors.accent else XpenzesColors.fill, CircleShape)
                                                .clickable { items[index] = item.copy(assigned = if (on) item.assigned - m.id else item.assigned + m.id) }
                                                .padding(horizontal = 10.dp, vertical = 6.dp).testTag("receipt_item_assign_${index}_${m.id}"))
                                    }
                                }
                            }
                        }
                        TextButton(onClick = { val i = ReceiptItem(name = "", price = BigDecimal.ZERO, assigned = listOfNotNull(me)); items += i; priceTexts[i.id] = "" },
                            modifier = Modifier.testTag("receipt_add_item_button")) { Text("+ " + str(R.string.add_item), color = XpenzesColors.accent) }
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            // Visible labels: once filled ("0.00") the placeholders disappear (matches iOS).
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text(str(R.string.tax), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                                XTextField(tax, { tax = it }, str(R.string.tax), "receipt_tax_field", keyboardType = amountKeyboard)
                            }
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text(str(R.string.tip), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                                XTextField(tip, { tip = it }, str(R.string.tip), "receipt_tip_field", keyboardType = amountKeyboard)
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(str(R.string.split_tax_and_tip_equally), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                            Switch(equalExtras, { equalExtras = it }, colors = SwitchDefaults.colors(checkedTrackColor = XpenzesColors.accent),
                                modifier = Modifier.testTag("receipt_tax_mode_toggle"))
                        }
                        val s = split()
                        if (s.shares.isNotEmpty()) Column(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(12.dp)) {
                            s.shares.forEach { (id, amount) -> Row { Text(name(id), color = XpenzesColors.text, modifier = Modifier.weight(1f)); Text(Money.format(amount, currency), color = XpenzesColors.text) } }
                            HorizontalDivider(color = XpenzesColors.border, modifier = Modifier.padding(vertical = 6.dp))
                            Row { Text(str(R.string.total), color = XpenzesColors.text, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f)); Text(Money.format(s.totalCalculated, currency), color = XpenzesColors.text, fontWeight = FontWeight.Bold) }
                        }
                        PrimaryButton(str(R.string.use_these_amounts), "receipt_confirm_button", {
                            // Rule 6: at least one item and one assignee.
                            when {
                                items.isEmpty() -> alert = str(R.string.no_items) to str(R.string.add_at_least_one_item)
                                s.shares.isEmpty() -> alert = str(R.string.nobody_assigned) to str(R.string.assign_at_least_one_item_to_someone)
                                !finishing -> {
                                    finishing = true
                                    scope.launch {
                                        // Shrinking a big photo takes a moment; don't freeze the screen for it.
                                        val jpeg = withContext(Dispatchers.Default) { runCatching { photo?.receiptJpeg() }.getOrNull() }
                                        onDone(ReceiptScanResult(merchant, currency, s.totalCalculated, s.byId, jpeg)); onDismiss()
                                    }
                                }
                            }
                        })
                    }
                }
            }
        }
    }
    alert?.let { (t, m) -> AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { alert = null }, title = { Text(t) }, text = { Text(m) },
        confirmButton = { TextButton(onClick = { alert = null }) { Text(str(R.string.ok)) } }) }
}
