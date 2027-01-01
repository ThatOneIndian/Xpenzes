package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.feature.groupdetail.PendingLogic

import com.hoshizora.xpenzes.ui.components.exposeTestTags
import android.app.Application
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.AmountExpression
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.SplitMode
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.ui.components.KeepWindowStill
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

@Composable
fun AddExpenseScreen(groupId: String, expenseId: Long?, userId: String?, prefs: Prefs, copyFrom: Long? = null, onDone: () -> Unit) {
    val app = LocalContext.current.applicationContext as Application
    val vm: AddExpenseViewModel = viewModel(key = "add-$groupId-$expenseId-$copyFrom") { AddExpenseViewModel(app, groupId, expenseId, copyFrom) }
    val s by vm.state.collectAsStateWithLifecycle()
    LaunchedEffect(Unit) { vm.load(userId) }
    // Saved: Android may close the app while the camera is in front. The scanner has to be back to receive the photo.
    var showScanner by rememberSaveable { mutableStateOf(false) }
    var amountFocused by remember { mutableStateOf(false) }
    // Rule 13: the field keeps its own cursor so an operator key leaves it after the symbol. Text set
    // from elsewhere (draft, receipt scan, evaluation on blur) puts the cursor at the end.
    var amountField by remember { mutableStateOf(TextFieldValue(s.amount, TextRange(s.amount.length))) }
    if (amountField.text != s.amount) amountField = TextFieldValue(s.amount, TextRange(s.amount.length))
    // Rule 16: the focused custom share and how an operator key types into it.
    var focusedShare by remember { mutableStateOf<ShareFocus?>(null) }
    if (showScanner) com.hoshizora.xpenzes.feature.receipt.ReceiptScannerDialog(s.members, userId, s.extraUnits, onDone = vm::applyScan, onDismiss = { showScanner = false })
    LaunchedEffect(s.saved) { if (s.saved) onDone() }
    KeepWindowStill() // expense-notes.md rule 10

    Column(Modifier.fillMaxSize().imePadding().testTag("add_expense_screen")) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(4.dp)) {
            IconButton(onClick = onDone, modifier = Modifier.testTag("back_button")) { Icon(Icons.Filled.ArrowBack, str(R.string.back), tint = XpenzesColors.text) }
            Text(if (vm.isEditing) str(R.string.edit_expense) else str(R.string.add_expense), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 26.sp, color = XpenzesColors.text)
        }
        if (s.loading) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = XpenzesColors.accent) }
            return@Column
        }
        Column(verticalArrangement = Arrangement.spacedBy(16.dp), modifier = Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp)) {
            XTextField(s.description, vm::onDescription, str(R.string.what_was_it_for), "expense_description_field")
            if (!vm.isEditing) {
                androidx.compose.material3.TextButton(onClick = { showScanner = true }, modifier = Modifier.testTag("scan_receipt_button")) {
                    Text(if (s.receiptJpeg == null) "📷 " + str(R.string.scan_receipt) else "📎 " + str(R.string.receipt_attached), color = XpenzesColors.accent)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                CurrencyPicker(s.currency, vm::onCurrency)
                XTextField(amountField, { amountField = it; vm.onAmount(it.text) }, if (s.currency.decimals == 0) "0" else "0.00", "expense_amount_field",
                    modifier = Modifier.onFocusChanged { f ->
                        // Rule 13: leaving the field replaces a valid expression with its result.
                        if (amountFocused && !f.isFocused) vm.onAmountFocusLost()
                        amountFocused = f.isFocused
                    },
                    keyboardType = if (s.currency.decimals == 0) KeyboardType.Number else KeyboardType.Decimal)
            }
            // Rule 13: live result while the amount is an expression (nothing while it's incomplete).
            if (AmountExpression.hasOperator(s.amount)) {
                ExpenseMath.amount(s.amount, s.currency)?.takeIf { it.signum() > 0 }?.let { value ->
                    Text("= ${Money.format(value, s.currency)}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                        textAlign = TextAlign.End, modifier = Modifier.fillMaxWidth().testTag("expense_amount_preview"))
                }
            }

            // pending-expenses.md rule 1: the amount is a quote; finalize it after paying.
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(str(R.string.final_amount_not_known_yet), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                Switch(s.pending, vm::onPending, enabled = !vm.isEditing, modifier = Modifier.testTag("pending_switch"),
                    colors = SwitchDefaults.colors(checkedTrackColor = XpenzesColors.accent))
            }
            if (s.pending) {
                Text(if (vm.isEditing) str(R.string.pending_use_finalize_once_its_paid) else str(R.string.enter_the_quote_youll_finalize_it_after_you_pay),
                    color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            }

            // Rule 2: the entered amount is the subtotal before tax.
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(str(R.string.add_tax), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                Switch(s.taxEnabled, vm::onTaxEnabled, colors = SwitchDefaults.colors(checkedTrackColor = XpenzesColors.accent))
            }
            if (s.taxEnabled) {
                XTextField(s.tax, vm::onTax, str(R.string.tax_percent), "tax_field", keyboardType = KeyboardType.Decimal)
                Text(str(R.string.total_with_tax_n, Money.format(s.total, s.currency)), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            }

            // Rule 6: the home-currency amount from the card statement; the saved rate comes from it.
            if (ChargedAmount.shows(s, prefs.homeCurrency)) {
                val home = prefs.homeCurrency
                Text(str(R.string.charged_to_card), color = XpenzesColors.text, style = MaterialTheme.typography.bodyMedium)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("${home.symbol} ${home.code}", color = XpenzesColors.textMuted, fontWeight = FontWeight.SemiBold)
                    XTextField(ChargedAmount.display(s, vm.rate(prefs.rates, s.currency), home, prefs.rates), vm::onCharged,
                        if (home.decimals == 0) "0" else "0.00", "charged_amount_field",
                        keyboardType = if (home.decimals == 0) KeyboardType.Number else KeyboardType.Decimal)
                }
                val hint = if (s.chargedEdited) {
                    val perUnit = Money.parseInput(s.charged)?.takeIf { s.total.signum() > 0 }
                        ?.divide(s.total, java.math.MathContext.DECIMAL64)
                        ?.setScale(if (s.currency.decimals == 0) 5 else 4, java.math.RoundingMode.HALF_UP)
                    str(R.string.saved_rate_1_n_n2_n3, s.currency.code, perUnit?.toPlainString() ?: "–", home.code)
                } else str(R.string.paid_by_card_enter_the_amount_on_your_statement)
                Text(hint, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("charged_amount_hint"))
            }

            PayerPicker(s, userId, vm::onPayer, vm::onSeveralPayers)
            if (s.severalPayers) PayerAmounts(s, userId, vm::onPayerAmount)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState()).testTag("category_picker")) {
                ExpenseCategory.ALL.forEach { c ->
                    val on = s.category == c.id
                    Text("${c.emoji} ${c.label}", color = if (on) XpenzesColors.background else c.color, style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.background(if (on) c.color else c.color.copy(alpha = 0.12f), CircleShape)
                            .clickable { vm.onCategory(c.id) }.padding(horizontal = 12.dp, vertical = 8.dp).testTag("category_${c.id}"))
                }
            }

            SplitSection(s, userId, vm) { id, insert ->
                if (insert != null) focusedShare = ShareFocus(id, insert)
                else if (focusedShare?.memberId == id) focusedShare = null
            }

            if (!vm.isEditing && !s.pending && !s.severalPayers) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.testTag("repeat_picker")) {
                    ExpenseFrequency.entries.forEach { f ->
                        val on = s.frequency == f
                        Text(f.label, color = if (on) XpenzesColors.background else XpenzesColors.text, style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.background(if (on) XpenzesColors.accent else XpenzesColors.fill, CircleShape)
                                .clickable { vm.onFrequency(f) }.padding(horizontal = 12.dp, vertical = 8.dp).testTag("repeat_${f.name.lowercase()}"))
                    }
                }
            }
            NoteField(s, vm::onNote)
            PrimaryButton(if (vm.isEditing) str(R.string.save_changes) else str(R.string.add_expense_2), "save_expense_button", { vm.save(prefs.rates, prefs.homeCurrency) }, isLoading = s.saving)
            Spacer(Modifier.height(24.dp))
        }
        // Rules 13 and 16: the number keyboards have no operator keys, so a bar sits on top of the keyboard.
        val share = focusedShare
        if (amountFocused || share != null) AmountOperatorBar(onOperator = { op ->
            if (share != null) share.insert(op)
            else {
                amountField = amountField.inserting(op)
                vm.onAmount(amountField.text)
            }
        })
    }

    s.alert?.let { (title, message) ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = vm::dismissAlert, title = { Text(title) }, text = { Text(message) },
            confirmButton = { TextButton(onClick = vm::dismissAlert) { Text(str(R.string.ok)) } })
    }
    if (s.notFound) AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = onDone, title = { Text(str(R.string.not_found)) }, text = { Text(str(R.string.this_expense_could_not_be_loaded)) },
        confirmButton = { TextButton(onClick = onDone, modifier = Modifier.testTag("expense_not_found_ok_button")) { Text(str(R.string.ok)) } })
}

/** specs/expense-notes.md */
@Composable
private fun NoteField(s: AddExpenseUiState, onNote: (String) -> Unit) {
    // Rule 10: the field follows its cursor above the keyboard by itself, but not the message under it.
    val section = remember { BringIntoViewRequester() }
    var focused by remember { mutableStateOf(false) }
    val keyboard = WindowInsets.ime.getBottom(LocalDensity.current)
    LaunchedEffect(s.noteTooLong, focused, keyboard) { if (s.noteTooLong && focused) section.bringIntoView() }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.bringIntoViewRequester(section)) {
        OutlinedTextField(
            value = s.note,
            onValueChange = onNote,
            placeholder = { Text(str(R.string.add_a_note_optional), color = XpenzesColors.text.copy(alpha = 0.38f)) },
            minLines = 2,
            maxLines = 6,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            textStyle = MaterialTheme.typography.bodyLarge,
            shape = RoundedCornerShape(Radii.md),
            colors = OutlinedTextFieldDefaults.colors(
                focusedContainerColor = XpenzesColors.fill, unfocusedContainerColor = XpenzesColors.fill,
                focusedBorderColor = XpenzesColors.accent, unfocusedBorderColor = XpenzesColors.border,
                focusedTextColor = XpenzesColors.text, unfocusedTextColor = XpenzesColors.text, cursorColor = XpenzesColors.accent,
            ),
            modifier = Modifier.fillMaxWidth().onFocusChanged { focused = it.isFocused }.testTag("expense_note_field"),
        )
        if (s.noteTooLong) {
            Text(str(R.string.notes_can_be_at_most_1000_characters), color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.testTag("expense_note_error"))
        }
    }
}

@Composable
private fun CurrencyPicker(current: Currency, onPick: (Currency) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Text("${current.symbol} ${current.code}", color = XpenzesColors.text, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.background(XpenzesColors.fill, RoundedCornerShape(Radii.md)).clickable { open = true }
                .padding(horizontal = 14.dp, vertical = 16.dp).testTag("currency_picker"))
        DropdownMenu(modifier = Modifier.exposeTestTags(), expanded = open, onDismissRequest = { open = false }) {
            Currency.entries.forEach { c -> DropdownMenuItem(text = { Text("${c.symbol} ${c.code}") }, onClick = { onPick(c); open = false }) }
        }
    }
}

@Composable
private fun PayerPicker(s: AddExpenseUiState, me: String?, onPick: (String) -> Unit, onSeveral: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    fun name(id: String?) = if (id == me) str(R.string.you) else s.members.firstOrNull { it.id == id }?.displayName ?: str(R.string.choose)
    Box {
        Row(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).clickable { open = true }
            .padding(14.dp).testTag("payer_picker")) {
            Text(str(R.string.paid_by), color = XpenzesColors.textMuted, modifier = Modifier.weight(1f))
            Text(if (s.severalPayers) str(R.string.several_people) else name(s.paidBy), color = XpenzesColors.text)
        }
        DropdownMenu(modifier = Modifier.exposeTestTags(), expanded = open, onDismissRequest = { open = false }) {
            s.members.forEach { m -> DropdownMenuItem(text = { Text(name(m.id)) }, onClick = { onPick(m.id); open = false }) }
            if (s.canHaveSeveralPayers) {
                DropdownMenuItem(text = { Text(str(R.string.several_people)) }, onClick = { onSeveral(); open = false },
                    modifier = Modifier.testTag("payer_several"))
            }
        }
    }
}

/** multiple-payers.md rule 1: what each member paid, tax included. */
@Composable
private fun PayerAmounts(s: AddExpenseUiState, me: String?, onAmount: (String, String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        s.members.forEach { m ->
            val text = s.payerAmounts[m.id].orEmpty()
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(12.dp)) {
                Text(if (m.id == me) str(R.string.you) else m.displayName, color = XpenzesColors.text, modifier = Modifier.weight(1f))
                BasicTextField(
                    value = text, onValueChange = { onAmount(m.id, it) }, singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = if (s.currency.decimals == 0) KeyboardType.Number else KeyboardType.Decimal),
                    textStyle = TextStyle(color = XpenzesColors.text, textAlign = TextAlign.End),
                    cursorBrush = SolidColor(XpenzesColors.accent),
                    decorationBox = { inner -> Box(contentAlignment = Alignment.CenterEnd) { if (text.isEmpty()) Text("0", color = XpenzesColors.textMuted); inner() } },
                    modifier = Modifier.width(120.dp).background(XpenzesColors.fill, RoundedCornerShape(Radii.sm)).padding(8.dp)
                        .testTag("payer_amount_field_${m.id}"),
                )
            }
        }
        val left = s.payersRemaining
        Text(if (left.signum() == 0) str(R.string.paid_in_full) else str(R.string.remaining_n, Money.format(left, s.currency)),
            color = if (left.signum() == 0) XpenzesColors.success else XpenzesColors.warning, fontWeight = FontWeight.Medium,
            modifier = Modifier.testTag("payers_remaining_text"))
    }
}

@Composable
private fun SplitSection(s: AddExpenseUiState, me: String?, vm: AddExpenseViewModel, onShareFocus: (String, ((String) -> Unit)?) -> Unit) {
    val preview = s.preview
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(str(R.string.split), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold)
        // On their own line: four modes don't fit beside the title on a small phone.
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.fillMaxWidth()) {
            listOf(SplitMode.EQUAL to str(R.string.equal), SplitMode.PERCENT to "%", SplitMode.SHARES to str(R.string.shares),
                SplitMode.CUSTOM to str(R.string.custom)).forEach { (mode, label) ->
                val on = s.mode == mode
                Text(label, color = if (on) XpenzesColors.background else XpenzesColors.text, fontWeight = FontWeight.SemiBold,
                    style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).background(if (on) XpenzesColors.accent else XpenzesColors.fill, CircleShape)
                        .clickable { vm.onMode(mode) }.padding(horizontal = 6.dp, vertical = 8.dp).testTag("split_mode_${mode.name.lowercase()}"))
            }
        }
        s.members.forEach { m ->
            val on = m.id in s.involved
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(12.dp)) {
                IconButton(onClick = { vm.toggle(m.id) }, modifier = Modifier.testTag("member_toggle_${m.id}")) {
                    Icon(Icons.Filled.CheckCircle, if (on) str(R.string.included) else str(R.string.not_included), tint = if (on) XpenzesColors.accent else XpenzesColors.border)
                }
                Text(if (m.id == me) str(R.string.you) else m.displayName, color = XpenzesColors.text, modifier = Modifier.weight(1f))
                if (s.mode == SplitMode.CUSTOM && on) {
                    CustomShareField(m.id, s.custom[m.id].orEmpty(), s.currency, vm, onShareFocus)
                } else if (s.mode == SplitMode.PERCENT && on) {
                    // Rule 15: the percentage, with the share it makes (tax included) beside it.
                    Text(PendingLogic.amountText(preview[m.id] ?: BigDecimal.ZERO, s.currency, s.pending), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                    BasicTextField(
                        value = s.percents[m.id] ?: "", onValueChange = { vm.onPercent(m.id, it) }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        textStyle = TextStyle(color = XpenzesColors.text, textAlign = TextAlign.End),
                        cursorBrush = SolidColor(XpenzesColors.accent),
                        decorationBox = { inner ->
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) { if ((s.percents[m.id] ?: "").isEmpty()) Text("0", color = XpenzesColors.textMuted); inner() }
                                Text(" %", color = XpenzesColors.textMuted)
                            }
                        },
                        modifier = Modifier.width(80.dp).background(XpenzesColors.fill, RoundedCornerShape(Radii.sm)).padding(8.dp).testTag("percent_field_${m.id}"),
                    )
                } else if (s.mode == SplitMode.SHARES && on) {
                    // Rule 17: the number of shares (blank = 1), with the amount it makes beside it.
                    Text(PendingLogic.amountText(preview[m.id] ?: BigDecimal.ZERO, s.currency, s.pending), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                    BasicTextField(
                        value = s.shareCounts[m.id] ?: "", onValueChange = { vm.onShareCount(m.id, it) }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        textStyle = TextStyle(color = XpenzesColors.text, textAlign = TextAlign.End),
                        cursorBrush = SolidColor(XpenzesColors.accent),
                        decorationBox = { inner ->
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("× ", color = XpenzesColors.textMuted)
                                Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) { if ((s.shareCounts[m.id] ?: "").isEmpty()) Text("1", color = XpenzesColors.textMuted); inner() }
                            }
                        },
                        modifier = Modifier.width(80.dp).background(XpenzesColors.fill, RoundedCornerShape(Radii.sm)).padding(8.dp).testTag("shares_field_${m.id}"),
                    )
                } else {
                    Text(PendingLogic.amountText(preview[m.id] ?: BigDecimal.ZERO, s.currency, s.pending), color = if (on) XpenzesColors.text else XpenzesColors.textMuted)
                }
            }
        }
        if (s.mode == SplitMode.SHARES) {
            Text(str(R.string.total_shares_n, ExpenseMath.percentText(s.totalShares)), color = XpenzesColors.textMuted, fontWeight = FontWeight.Medium,
                modifier = Modifier.testTag("total_shares_text"))
        } else if (s.mode != SplitMode.EQUAL) {
            val isPercent = s.mode == SplitMode.PERCENT
            val left = if (isPercent) s.remainingPercent else s.remaining
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    when {
                        left.signum() == 0 -> if (isPercent) str(R.string.s_100_percent_allocated) else str(R.string.all_allocated)
                        isPercent -> str(R.string.remaining_n_percent, ExpenseMath.percentText(left))
                        else -> str(R.string.remaining_n, Money.format(left, s.currency))
                    },
                    color = if (left.signum() == 0) XpenzesColors.success else XpenzesColors.warning, fontWeight = FontWeight.Medium,
                    modifier = Modifier.weight(1f).testTag("remaining_balance_text"))
                // Rules 14 and 15.4.
                if (s.splitRemainingResult != null) {
                    TextButton(onClick = vm::splitRemaining, modifier = Modifier.testTag("split_remaining_button")) {
                        Text(str(R.string.split_remaining), color = XpenzesColors.accent, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
        if (s.mode != SplitMode.EQUAL && s.taxEnabled) {
            Text(str(R.string.shares_scale_with_tax_so_they_add_up_to_the_total), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
        }
    }
}

private class ShareFocus(val memberId: String, val insert: (String) -> Unit)

/** Types [op] at the cursor (replacing any selection) and puts the cursor after it. */
internal fun TextFieldValue.inserting(op: String) =
    TextFieldValue(text.replaceRange(selection.min, selection.max, op), TextRange(selection.min + op.length))

/**
 * Rule 16: one member's custom amount, with the live result while it's an expression. [onFocus] gets
 * the way to type an operator into this field, or null once it isn't focused any more.
 */
@Composable
private fun CustomShareField(id: String, text: String, currency: Currency, vm: AddExpenseViewModel, onFocus: (String, ((String) -> Unit)?) -> Unit) {
    // Like the amount: the field keeps its own cursor; text set from elsewhere puts it at the end.
    var field by remember(id) { mutableStateOf(TextFieldValue(text, TextRange(text.length))) }
    if (field.text != text) field = TextFieldValue(text, TextRange(text.length))
    var focused by remember(id) { mutableStateOf(false) }
    fun type(value: TextFieldValue) {
        if (!ExpenseMath.isShareInput(value.text)) return
        field = value
        vm.onCustom(id, value.text)
    }
    // The field can go away while focused (mode or member switched off): take the operator bar with it.
    val currentOnFocus by rememberUpdatedState(onFocus)
    DisposableEffect(id) { onDispose { currentOnFocus(id, null) } }
    // Rule 16.2: the field follows its cursor above the operator bar by itself, but not the result under it.
    val section = remember { BringIntoViewRequester() }
    var height by remember { mutableIntStateOf(0) }
    val keyboard = WindowInsets.ime.getBottom(LocalDensity.current)
    LaunchedEffect(focused, keyboard, height) {
        if (!focused) return@LaunchedEffect
        withFrameNanos {} // the new sizes are laid out by the next frame
        section.bringIntoView()
    }
    Column(
        horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.bringIntoViewRequester(section).onSizeChanged { height = it.height },
    ) {
        BasicTextField(
            value = field, onValueChange = ::type, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = if (currency.decimals == 0) KeyboardType.Number else KeyboardType.Decimal),
            textStyle = TextStyle(color = XpenzesColors.text, textAlign = TextAlign.End),
            cursorBrush = SolidColor(XpenzesColors.accent),
            decorationBox = { inner -> Box(contentAlignment = Alignment.CenterEnd) { if (text.isEmpty()) Text("0", color = XpenzesColors.textMuted); inner() } },
            modifier = Modifier.onFocusChanged { f ->
                if (f.isFocused && !focused) onFocus(id) { op -> type(field.inserting(op)) }
                if (!f.isFocused && focused) { onFocus(id, null); vm.onCustomFocusLost(id) }
                focused = f.isFocused
            }.width(120.dp).background(XpenzesColors.fill, RoundedCornerShape(Radii.sm)).padding(8.dp).testTag("custom_amount_field_$id"),
        )
        if (AmountExpression.hasOperator(text)) {
            ExpenseMath.amount(text, currency)?.takeIf { it.signum() >= 0 }?.let { value ->
                Text("= ${Money.format(value, currency)}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("custom_amount_preview_$id"))
            }
        }
    }
}

/** + − × ÷ above the keyboard while an amount or a custom share is focused (rules 13, 16; pending-expenses.md 5.1). Done closes the keyboard. */
@Composable
internal fun AmountOperatorBar(onOperator: (String) -> Unit) {
    val focus = LocalFocusManager.current
    // Rule 13.1: real key-sized buttons (48 dp tall), not small text buttons (beta feedback).
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface).padding(horizontal = 12.dp, vertical = 6.dp).testTag("amount_operator_bar"),
    ) {
        listOf("plus" to "+", "minus" to "\u2212", "times" to "\u00D7", "divide" to "\u00F7").forEach { (name, symbol) ->
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.width(60.dp).height(48.dp)
                    .background(XpenzesColors.fill, RoundedCornerShape(Radii.sm))
                    .clickable(onClickLabel = name) { onOperator(symbol) }
                    .testTag("amount_op_$name"),
            ) {
                Text(symbol, color = XpenzesColors.text, fontSize = 26.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        Spacer(Modifier.weight(1f))
        TextButton(onClick = { focus.clearFocus() }) { Text(str(R.string.done), color = XpenzesColors.accent) }
    }
}
