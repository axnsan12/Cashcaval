package me.cvjd.cashcaval

import android.app.Activity
import androidx.activity.result.ActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationRequest.ResourceParameter
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.Scope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Opens Google's file picker through the authorization flow of Google Play services. A file the user
 * picks joins the files the drive.file scope covers for Cashcaval, so Cashcaval can read files another app
 * created, such as the attachments Cashew uploaded.
 *
 * Dart calls `pick` with the ids of the files to show (empty shows all) and whether folders may be
 * picked. The result is the list of ids the user picked; it is empty when the user cancels.
 */
class DrivePicker(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/drive_picker"
        private const val DRIVE_FILE = "https://www.googleapis.com/auth/drive.file"
        private const val PICKED_FILE_IDS = "picked_file_ids"
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private var pending: MethodChannel.Result? = null

    // Registered while the activity is created, as the activity result API requires.
    private val launcher = activity.registerForActivityResult(
        ActivityResultContracts.StartIntentSenderForResult(), ::onPickerResult
    )

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick(
                    call.argument<List<String>>("fileIds") ?: emptyList(),
                    call.argument<Boolean>("allowFolders") ?: false,
                    result
                )
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        pending?.error("detached", "The activity went away", null)
        pending = null
    }

    private fun pick(fileIds: List<String>, allowFolders: Boolean, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "The picker is already open", null)
            return
        }
        val builder = AuthorizationRequest.builder()
            .setRequestedScopes(listOf(Scope(DRIVE_FILE)))
            .setOptOutIncludingGrantedScopes(true)
            .setPrompt(AuthorizationRequest.Prompt.CONSENT)
            .addResourceParameter(ResourceParameter.PICKER_OAUTH_TRIGGER, "true")
            .addResourceParameter(ResourceParameter.PICKER_ALLOW_MULTIPLE, "true")
        if (fileIds.isNotEmpty()) {
            builder.addResourceParameter(ResourceParameter.PICKER_FILE_IDS, fileIds.joinToString(","))
        }
        if (allowFolders) {
            builder.addResourceParameter(ResourceParameter.PICKER_ALLOW_FOLDER_SELECTION, "true")
        }
        Identity.getAuthorizationClient(activity).authorize(builder.build())
            .addOnSuccessListener { authorization ->
                val intent = authorization.pendingIntent
                if (authorization.hasResolution() && intent != null) {
                    pending = result
                    launcher.launch(IntentSenderRequest.Builder(intent.intentSender).build())
                } else {
                    result.success(pickedIds(authorization))
                }
            }
            .addOnFailureListener { error -> result.error("authorize", error.message, null) }
    }

    private fun onPickerResult(activityResult: ActivityResult) {
        val result = pending ?: return
        pending = null
        if (activityResult.resultCode != Activity.RESULT_OK) {
            result.success(emptyList<String>())
            return
        }
        try {
            val authorization = Identity.getAuthorizationClient(activity)
                .getAuthorizationResultFromIntent(activityResult.data)
            result.success(pickedIds(authorization))
        } catch (error: ApiException) {
            result.error("picker", error.message, null)
        }
    }

    private fun pickedIds(authorization: AuthorizationResult): List<String> =
        authorization.tokenResponseParams?.getString(PICKED_FILE_IDS)
            ?.split(",")
            ?.map { it.trim() }
            ?.filter { it.isNotEmpty() }
            ?: emptyList()
}
