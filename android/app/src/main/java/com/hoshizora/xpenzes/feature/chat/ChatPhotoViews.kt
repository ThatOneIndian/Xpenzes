package com.hoshizora.xpenzes.feature.chat

import android.graphics.Bitmap
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import kotlinx.coroutines.CancellationException

/** Material "image" (not in the core icon set). */
internal val PhotoIcon: ImageVector by lazy {
    ImageVector.Builder("Photo", 24.dp, 24.dp, 24f, 24f).addPath(
        PathParser().parsePathString(
            "M21 19V5c0-1.1-.9-2-2-2H5c-1.1 0-2 .9-2 2v14c0 1.1.9 2 2 2h14c1.1 0 2-.9 2-2z " +
                "M8.5 13.5l2.5 3.01L14.5 12l4.5 6H5l3.5-4.5z",
        ).toNodes(),
        pathFillType = androidx.compose.ui.graphics.PathFillType.EvenOdd,
        fill = SolidColor(Color.Black),
    ).build()
}

/** A message's photo at its final size: spinner, picture, or a tap-to-retry error. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun ChatPhotoImage(ref: ChatPhotoRef, tag: String, onOpen: (Bitmap) -> Unit, onLongPress: () -> Unit) {
    var bitmap by remember(ref.path) { mutableStateOf(ChatPhotoStore.cached(ref.path)) }
    var failed by remember(ref.path) { mutableStateOf(false) }
    var attempt by remember(ref.path) { mutableIntStateOf(0) }
    // The list is lazy, so this runs when the photo scrolls into view.
    LaunchedEffect(ref.path, attempt) {
        if (bitmap != null) return@LaunchedEffect
        try {
            bitmap = ChatPhotoStore.load(ref.path)
        } catch (e: Throwable) {
            if (e is CancellationException) throw e
            failed = true
        }
    }
    val size = ChatPhoto.displaySize(ref.width, ref.height)
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier.size(size.width.dp, size.height.dp).clip(RoundedCornerShape(Radii.lg)).background(XpenzesColors.fill)
            .combinedClickable(
                onClick = {
                    val shown = bitmap
                    if (shown != null) onOpen(shown) else if (failed) { failed = false; attempt++ }
                },
                onLongClick = onLongPress,
            )
            .testTag(tag),
    ) {
        val shown = bitmap
        when {
            shown != null -> Image(shown.asImageBitmap(), contentDescription = str(R.string.photo), contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            failed -> Text(str(R.string.couldnt_load_the_photo_tap_to_retry), color = XpenzesColors.danger, textAlign = TextAlign.Center,
                style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(8.dp))
            else -> CircularProgressIndicator(color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.size(24.dp))
        }
    }
}

/** A photo that is still only on this device (composer preview, pending message). */
@Composable
internal fun LocalPhotoImage(photo: ChatPhotoDraft, modifier: Modifier) {
    var bitmap by remember(photo) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(photo) { bitmap = ChatPhotoStore.decode(photo.jpeg) }
    Box(modifier.clip(RoundedCornerShape(Radii.lg)).background(XpenzesColors.fill)) {
        bitmap?.let { Image(it.asImageBitmap(), contentDescription = str(R.string.photo), contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()) }
    }
}

/** Full size with pinch to zoom. */
@Composable
internal fun ChatPhotoViewer(bitmap: Bitmap, onClose: () -> Unit) {
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    var box by remember { mutableStateOf(IntSize.Zero) }
    val transform = rememberTransformableState { zoom, pan, _ ->
        scale = (scale * zoom).coerceIn(1f, 5f)
        // Keep the zoomed picture over the screen.
        val maxX = box.width * (scale - 1) / 2
        val maxY = box.height * (scale - 1) / 2
        offset = Offset((offset.x + pan.x).coerceIn(-maxX, maxX), (offset.y + pan.y).coerceIn(-maxY, maxY))
    }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().exposeTestTags().background(Color.Black).testTag("chat_photo_viewer")) {
            Image(
                bitmap.asImageBitmap(), contentDescription = str(R.string.photo), contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize().onSizeChanged { box = it }.transformable(transform)
                    .graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y },
            )
            IconButton(
                onClick = onClose,
                modifier = Modifier.align(Alignment.TopEnd).systemBarsPadding().padding(8.dp)
                    .background(Color.Black.copy(alpha = 0.5f), CircleShape).testTag("chat_photo_close"),
            ) { Icon(Icons.Filled.Close, contentDescription = str(R.string.close), tint = Color.White) }
        }
    }
}
