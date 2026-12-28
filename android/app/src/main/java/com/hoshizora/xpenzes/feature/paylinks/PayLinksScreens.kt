package com.hoshizora.xpenzes.feature.paylinks

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.core.net.toUri
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.safety.BlockStore
import com.hoshizora.xpenzes.feature.safety.ReportTarget
import com.hoshizora.xpenzes.feature.safety.SafetyPerson
import com.hoshizora.xpenzes.feature.safety.rememberSafetyActions
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.ui.ScreenViewModelScope
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal

/** Rule 9 / 17: https links via ACTION_VIEW (the system picks the installed app, else the browser); copy shows "Copied". */
object PayLinkActions {
    fun open(context: Context, url: String) {
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, url.toUri()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    fun copy(context: Context, text: String) {
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        clipboard.setPrimaryClip(ClipData.newPlainText(null, text))
        Toast.makeText(context, str(R.string.copied), Toast.LENGTH_SHORT).show()
    }
}

// ---------------------------------------------------------------- Settings -> How to pay me

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PayMethodsScreen(onBack: () -> Unit, vm: PayMethodsViewModel = viewModel()) {
    val state by vm.state.collectAsStateWithLifecycle()
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).testTag("pay_methods_screen")) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(4.dp)) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) { Icon(Icons.Filled.ArrowBack, str(R.string.back), tint = XpenzesColors.text) }
            Text(str(R.string.how_to_pay_me), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
        }
        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(20.dp)) {
            Text(str(R.string.xpenzes_never_asks_for_bank_details_we_only_store_your_publi), color = XpenzesColors.textMuted,
                style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("pay_methods_bank_note"))
            when (state.phase) {
                PayMethodsUiState.Phase.Loading -> CircularProgressIndicator(color = XpenzesColors.accent, modifier = Modifier.padding(top = 12.dp).testTag("pay_methods_loading"))
                PayMethodsUiState.Phase.Error -> {
                    Text(str(R.string.couldnt_load_your_payment_methods), color = XpenzesColors.danger, modifier = Modifier.testTag("pay_methods_error_text"))
                    PrimaryButton(str(R.string.try_again), "pay_methods_retry", vm::load)
                }
                PayMethodsUiState.Phase.Loaded -> {
                    if (state.methods.isEmpty()) {
                        Text(str(R.string.no_payment_methods_yet_add_one_so_people_in_your_groups_can), color = XpenzesColors.textMuted,
                            modifier = Modifier.testTag("pay_methods_empty_text"))
                    }
                    state.methods.forEachIndexed { i, m ->
                        MethodRow(m, isFirst = i == 0, isLast = i == state.methods.lastIndex,
                            onEdit = { vm.openEdit(m.kind) }, onDelete = { vm.askDelete(m.kind) },
                            onUp = { vm.move(m.kind, up = true) }, onDown = { vm.move(m.kind, up = false) })
                    }
                    if (state.canAdd) PrimaryButton(str(R.string.add_payment_method), "pay_method_add", vm::openAdd)
                }
            }
        }
    }

    state.editor?.let { PayMethodEditor(it, vm) }
    state.confirmDelete?.let { kind ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = vm::cancelDelete,
            title = { Text(str(R.string.remove_n_2, kind.brand)) },
            text = { Text(str(R.string.people_in_your_groups_wont_see_it_in_settle_up_any_more)) },
            confirmButton = { TextButton(onClick = vm::confirmDelete, modifier = Modifier.testTag("pay_method_delete_confirm")) { Text(str(R.string.remove), color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = vm::cancelDelete) { Text(str(R.string.cancel)) } })
    }
    state.failure?.let {
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = vm::dismissFailure, title = { Text(str(R.string.error)) }, text = { Text(it) },
            confirmButton = { TextButton(onClick = vm::dismissFailure) { Text(str(R.string.ok)) } })
    }
}

@Composable
private fun MethodRow(m: PayMethod, isFirst: Boolean, isLast: Boolean, onEdit: () -> Unit, onDelete: () -> Unit, onUp: () -> Unit, onDown: () -> Unit) {
    val k = m.kind.code
    Row(verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(start = 16.dp, top = 4.dp, bottom = 4.dp, end = 4.dp)) {
        Column(Modifier.weight(1f).clickable(onClick = onEdit).padding(vertical = 8.dp).testTag("pay_method_row_$k")) {
            Text(m.kind.brand, color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
            Text(PayLinksLogic.displayHandle(m.kind, m.handle), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        }
        IconButton(onClick = onUp, enabled = !isFirst, modifier = Modifier.testTag("pay_method_move_up_$k")) {
            Icon(Icons.Filled.KeyboardArrowUp, str(R.string.move_up), tint = if (isFirst) XpenzesColors.border else XpenzesColors.text)
        }
        IconButton(onClick = onDown, enabled = !isLast, modifier = Modifier.testTag("pay_method_move_down_$k")) {
            Icon(Icons.Filled.KeyboardArrowDown, str(R.string.move_down), tint = if (isLast) XpenzesColors.border else XpenzesColors.text)
        }
        TextButton(onClick = onDelete, modifier = Modifier.testTag("pay_method_delete_$k")) { Text(str(R.string.remove), color = XpenzesColors.danger) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PayMethodEditor(editor: PayEditorState, vm: PayMethodsViewModel) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(modifier = Modifier.exposeTestTags(), sheetState = sheetState, onDismissRequest = vm::cancelEditor, containerColor = XpenzesColors.surface) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp).testTag("pay_method_editor")) {
            Text(if (editor.editing == null) str(R.string.add_payment_method) else editor.kind.brand,
                color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium)
            if (editor.editing == null) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    editor.availableKinds.forEach { kind ->
                        val selected = kind == editor.kind
                        OutlinedButton(onClick = { vm.selectKind(kind) },
                            border = androidx.compose.foundation.BorderStroke(if (selected) 2.dp else 1.dp, if (selected) XpenzesColors.accent else XpenzesColors.border),
                            modifier = Modifier.testTag("pay_method_kind_${kind.code}")) {
                            Text(kind.brand, color = if (selected) XpenzesColors.accent else XpenzesColors.text)
                        }
                    }
                }
            }
            // ASCII keyboard, no autocorrect, no auto-capitalization (spec: Editor).
            OutlinedTextField(
                value = editor.handle, onValueChange = vm::setHandle,
                placeholder = { Text(editor.kind.fieldHint, color = XpenzesColors.text.copy(alpha = 0.38f)) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, keyboardType = KeyboardType.Ascii),
                textStyle = MaterialTheme.typography.bodyLarge,
                shape = RoundedCornerShape(Radii.md),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedContainerColor = XpenzesColors.fill, unfocusedContainerColor = XpenzesColors.fill,
                    focusedBorderColor = XpenzesColors.accent, unfocusedBorderColor = XpenzesColors.border,
                    focusedTextColor = XpenzesColors.text, unfocusedTextColor = XpenzesColors.text, cursorColor = XpenzesColors.accent),
                modifier = Modifier.fillMaxWidth().testTag("pay_method_handle_field"))
            editor.error?.let { Text(it.message(editor.kind), color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("pay_method_error_text")) }
            PrimaryButton(str(R.string.save), "pay_method_save", vm::save, isLoading = editor.saving)
            TextButton(onClick = vm::cancelEditor, modifier = Modifier.fillMaxWidth().testTag("pay_method_cancel")) { Text(str(R.string.cancel), color = XpenzesColors.accent) }
        }
    }
}

// ---------------------------------------------------------------- Settle Up section

/**
 * "Pay {creditor} with" under the Settle Up amount field. The caller shows it only to the debtor
 * ([PayLinksLogic.showsPaySection]). [amountText] is the field's current text, read when a button is tapped.
 */
@Composable
fun SettlePaySection(creditorId: String, creditorName: String, debt: BigDecimal, currency: Currency, groupName: String, amountText: String) {
    ScreenViewModelScope {
        // ScreenViewModelScope is already one store per visit; a stable key keeps the loaded list and the "Paid?" prompt across rotation.
        val vm: PayOptionsViewModel = viewModel(key = "settle_pay_$creditorId") { PayOptionsViewModel(creditorId) }
        val state by vm.state.collectAsStateWithLifecycle()
        val context = LocalContext.current
        // Rule 10: the field's valid amount (<= debt), else the full debt; read again on every tap.
        val used = PayLinksLogic.settleAmount(amountText, debt, currency)
        Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth().testTag("settle_pay_with_section")) {
            Text(str(R.string.pay_n_with, creditorName), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
            when (state.phase) {
                PayOptionsUiState.Phase.Loading -> CircularProgressIndicator(color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp).testTag("settle_pay_loading"))
                PayOptionsUiState.Phase.Error -> Text(str(R.string.couldnt_load_payment_options), color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("settle_pay_error_text"))
                PayOptionsUiState.Phase.Loaded -> {
                    if (state.methods.isEmpty()) Text(str(R.string.n_hasnt_added_payment_methods_yet, creditorName), color = XpenzesColors.textMuted,
                        style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("settle_pay_empty_text"))
                    state.methods.forEach { m ->
                        val link = PayLinksLogic.buildPayLink(m.kind, m.handle, used, currency, groupName, LinkContext.Settle)
                        Column {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                OutlinedButton(onClick = {
                                    // Re-read on tap (rule 10): the link for the amount typed right now.
                                    val tapped = PayLinksLogic.buildPayLink(m.kind, m.handle, PayLinksLogic.settleAmount(amountText, debt, currency), currency, groupName, LinkContext.Settle)
                                    PayLinkActions.open(context, tapped.url); vm.markOpened()
                                }, modifier = Modifier.weight(1f).testTag("settle_pay_with_${m.kind.code}")) {
                                    Text(str(R.string.open_n, m.kind.brand), color = XpenzesColors.accent)
                                }
                                TextButton(onClick = { PayLinkActions.copy(context, PayLinksLogic.displayHandle(m.kind, m.handle)) },
                                    modifier = Modifier.testTag("settle_copy_handle_${m.kind.code}").semantics { contentDescription = str(R.string.copy) + " " + PayLinksLogic.displayHandle(m.kind, m.handle) }) {
                                    Text(PayLinksLogic.displayHandle(m.kind, m.handle), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                                }
                            }
                            link.amountNote?.let {
                                Text(PayLinksLogic.amountNoteText(it, Money.format(used, currency)), color = XpenzesColors.textMuted,
                                    style = MaterialTheme.typography.labelSmall, modifier = Modifier.testTag("settle_pay_amount_note_${m.kind.code}"))
                            }
                        }
                    }
                }
            }
            if (state.opened) Text(str(R.string.paid_n_record_it_below_so_your_balance_updates, creditorName), color = XpenzesColors.success,
                style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("settle_paid_prompt"))
        }
    }
}

// ---------------------------------------------------------------- Profile card

/** Group detail -> Members -> a member's card button. Links carry no amount and no note (`card` context). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MemberCardSheet(memberId: String, fullName: String, firstName: String, onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(modifier = Modifier.exposeTestTags(), sheetState = sheetState, onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        ScreenViewModelScope {
            val vm: PayOptionsViewModel = viewModel(key = "member_card_$memberId") { PayOptionsViewModel(memberId) }
            val state by vm.state.collectAsStateWithLifecycle()
            val context = LocalContext.current
            Column(verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp).testTag("member_card")) {
                Text(fullName, color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.testTag("member_card_name"))
                Text(str(R.string.how_n_likes_to_be_paid, firstName), color = XpenzesColors.textMuted)
                when (state.phase) {
                    PayOptionsUiState.Phase.Loading -> CircularProgressIndicator(color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp).testTag("member_card_loading"))
                    PayOptionsUiState.Phase.Error -> Text(str(R.string.couldnt_load_payment_options), color = XpenzesColors.danger, modifier = Modifier.testTag("member_card_error_text"))
                    PayOptionsUiState.Phase.Loaded -> {
                        if (state.methods.isEmpty()) Text(str(R.string.n_hasnt_added_payment_methods_yet, firstName), color = XpenzesColors.textMuted,
                            modifier = Modifier.testTag("member_card_empty_text"))
                        state.methods.forEach { m ->
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                OutlinedButton(onClick = {
                                    val link = PayLinksLogic.buildPayLink(m.kind, m.handle, BigDecimal.ZERO, Currency.USD, "", LinkContext.Card)
                                    PayLinkActions.open(context, link.url)
                                }, modifier = Modifier.weight(1f).testTag("member_card_pay_${m.kind.code}")) { Text(str(R.string.open_n, m.kind.brand), color = XpenzesColors.accent) }
                                TextButton(onClick = { PayLinkActions.copy(context, PayLinksLogic.displayHandle(m.kind, m.handle)) },
                                    modifier = Modifier.testTag("member_card_copy_${m.kind.code}").semantics { contentDescription = str(R.string.copy) + " " + PayLinksLogic.displayHandle(m.kind, m.handle) }) {
                                    Text(PayLinksLogic.displayHandle(m.kind, m.handle), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                                }
                            }
                        }
                    }
                }
                // specs/chat-safety.md: the card only opens for other people.
                val safety = rememberSafetyActions()
                val person = SafetyPerson(memberId, fullName)
                val blocked by BlockStore.shared.ids.collectAsStateWithLifecycle()
                Row {
                    TextButton(onClick = { safety.report(ReportTarget.person(person)) }, modifier = Modifier.testTag("member_card_report")) {
                        Text(str(R.string.report), color = XpenzesColors.textMuted)
                    }
                    if (memberId !in blocked) TextButton(onClick = { safety.block(person) }, modifier = Modifier.testTag("member_card_block")) {
                        Text(str(R.string.block), color = XpenzesColors.danger)
                    }
                }
                PrimaryButton(str(R.string.done), "member_card_done", onDismiss)
            }
        }
    }
}
