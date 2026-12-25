// cspell:ignore SYNCADAPTER
package org.autobutler

import android.Manifest
import android.app.Activity
import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import android.provider.CalendarContract.Reminders
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * The phone's own calendar, as far as Quark's one calendar in it (#4890), on
 * the `org.autobutler.quark/phone_calendar` channel: `access`,
 * `requestAccess`, `calendar`, `createCalendar`, `deleteCalendar`, `events`,
 * `saveEvent`, `deleteEvent` and `acknowledge`, and `changed` sent back when
 * the phone's calendar changes. `lib/services/phone_calendar.dart` says what
 * each one means. This is the bridge only: what to sync and which side wins
 * is decided in Dart.
 *
 * The calendar belongs to a local account ([CalendarContract.ACCOUNT_TYPE_LOCAL]),
 * so Android never uploads it anywhere. Every call names that account and a
 * calendar id, and no row outside that calendar is read or written.
 *
 * Every read and write says it comes from a sync adapter ([syncUri]). That is
 * what keeps the app's own writes from being marked as the person's changes,
 * and lets it read and clear `DIRTY` and `DELETED`. It needs no Android
 * account and no sync service.
 *
 * Android only keeps a deleted event as a `DELETED` row when the event has a
 * `_SYNC_ID`; one without is removed at once. So a saved event carries the
 * caller's `syncId` there, and a delete on the phone can be told from an
 * event that was never synced.
 *
 * An all-day event is midnight UTC to midnight UTC in the `UTC` zone, which
 * is both Android's rule and what crosses the channel. A repeating event has
 * a `DURATION` and no `DTEND`, as the provider requires.
 */
object PhoneCalendarChannel {
    private const val CHANNEL = "org.autobutler.quark/phone_calendar"
    private const val PREFS = "org.autobutler.quark.phone_calendar"
    private const val ASKED = "asked"
    private const val ACCOUNT_NAME = "Quark"
    private const val ACCOUNT_TYPE = CalendarContract.ACCOUNT_TYPE_LOCAL
    private const val PERMISSION_REQUEST = 4890
    private const val CALENDAR_COLOR = 0xFF3B6FD4.toInt()
    private val PERMISSIONS = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
    private val EVENT_COLUMNS = arrayOf(
        Events._ID,
        Events._SYNC_ID,
        Events.TITLE,
        Events.EVENT_LOCATION,
        Events.DESCRIPTION,
        Events.DTSTART,
        Events.DTEND,
        Events.DURATION,
        Events.ALL_DAY,
        Events.EVENT_TIMEZONE,
        Events.RRULE,
        Events.EXDATE,
        Events.ORIGINAL_ID,
        Events.ORIGINAL_INSTANCE_TIME,
        Events.STATUS,
        Events.DIRTY,
        Events.DELETED,
    )

    private val main = Handler(Looper.getMainLooper())
    private var worker: ExecutorService? = null
    private var channel: MethodChannel? = null
    private var observer: ContentObserver? = null
    private var appContext: Context? = null
    private var pendingPermission: MethodChannel.Result? = null

    /** A call the Dart side got wrong, or an event that is not there. */
    private class Refused(val code: String, message: String) : Exception(message)

    fun register(messenger: BinaryMessenger, activity: Activity) {
        detach()
        val context = activity.applicationContext
        appContext = context
        val calls = Executors.newSingleThreadExecutor()
        worker = calls
        channel = MethodChannel(messenger, CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "access" -> result.success(access(context))
                    "requestAccess" -> requestAccess(activity, result)
                    "calendar", "createCalendar", "deleteCalendar", "events", "saveEvent", "deleteEvent",
                    "acknowledge",
                    -> calls.execute { answer(context, call, result) }
                    else -> result.notImplemented()
                }
            }
        }
        watch(context)
    }

    /** Stops watching the calendar once the engine it reported to is gone. */
    fun detach() {
        observer?.let { appContext?.contentResolver?.unregisterContentObserver(it) }
        observer = null
        channel = null
        worker?.shutdown()
        worker = null
    }

    /** Answers a [requestAccess] with what the person chose. */
    fun onRequestPermissionsResult(activity: Activity, requestCode: Int): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        watch(activity.applicationContext)
        pendingPermission?.success(access(activity))
        pendingPermission = null
        return true
    }

    // The provider work happens off the main thread; the answer goes back on it.
    private fun answer(context: Context, call: MethodCall, result: MethodChannel.Result) {
        val outcome = try {
            if (!allowed(context)) throw Refused("no_access", "The phone does not allow calendar access.")
            val resolver = context.contentResolver
            val value: Any? = when (call.method) {
                "calendar" -> findCalendar(resolver, call.argument<String>("id")!!.toLong())
                "createCalendar" -> createCalendar(resolver, call.argument<String>("title")!!)
                "deleteCalendar" -> {
                    val id = call.argument<String>("id")!!.toLong()
                    if (findCalendar(resolver, id) != null) {
                        resolver.delete(syncUri(ContentUris.withAppendedId(Calendars.CONTENT_URI, id)), null, null)
                    }
                    null
                }
                else -> {
                    val calendarId = call.argument<String>("calendarId")!!.toLong()
                    if (findCalendar(resolver, calendarId) == null) {
                        throw Refused("no_calendar", "The Quark calendar is not on this phone.")
                    }
                    when (call.method) {
                        "events" -> events(resolver, calendarId)
                        "saveEvent" -> saveEvent(resolver, calendarId, call)
                        "deleteEvent" -> deleteEvent(resolver, calendarId, call)
                        else -> acknowledge(resolver, calendarId, call.argument<List<String>>("ids")!!)
                    }
                }
            }
            Result.success(value)
        } catch (e: Exception) {
            Result.failure(e)
        }
        main.post {
            outcome.fold(
                { result.success(it) },
                { result.error((it as? Refused)?.code ?: "phone_calendar_failed", it.message, null) },
            )
        }
    }

    private fun allowed(context: Context) =
        PERMISSIONS.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    // Android does not say whether it has asked before, so the app remembers.
    private fun access(context: Context): String = when {
        allowed(context) -> "allowed"
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(ASKED, false) -> "denied"
        else -> "notAsked"
    }

    private fun requestAccess(activity: Activity, result: MethodChannel.Result) {
        if (allowed(activity)) {
            result.success("allowed")
            return
        }
        activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(ASKED, true).apply()
        pendingPermission?.success(access(activity))
        pendingPermission = result
        activity.requestPermissions(PERMISSIONS, PERMISSION_REQUEST)
    }

    // Watching needs the permission, so this runs again once it is granted.
    // It fires for the app's own writes too.
    private fun watch(context: Context) {
        if (observer != null || !allowed(context)) return
        val created = object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) {
                channel?.invokeMethod("changed", null)
            }
        }
        try {
            context.contentResolver.registerContentObserver(Events.CONTENT_URI, true, created)
            observer = created
        } catch (_: SecurityException) {
            // The permission went away in between; the next grant tries again.
        }
    }

    private fun syncUri(uri: Uri): Uri = uri.buildUpon()
        .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
        .appendQueryParameter(Calendars.ACCOUNT_NAME, ACCOUNT_NAME)
        .appendQueryParameter(Calendars.ACCOUNT_TYPE, ACCOUNT_TYPE)
        .build()

    /** The calendar [id] when it is one Quark made, and nothing otherwise. */
    private fun findCalendar(resolver: ContentResolver, id: Long): Map<String, Any?>? = resolver.query(
        syncUri(Calendars.CONTENT_URI),
        arrayOf(Calendars._ID),
        "${Calendars._ID} = ? AND ${Calendars.ACCOUNT_NAME} = ? AND ${Calendars.ACCOUNT_TYPE} = ?",
        arrayOf(id.toString(), ACCOUNT_NAME, ACCOUNT_TYPE),
        null,
    )?.use { if (it.moveToFirst()) calendarRef(id) else null }

    // A local account's calendar never leaves the phone.
    private fun calendarRef(id: Long) = mapOf("id" to id.toString(), "store" to "device")

    private fun createCalendar(resolver: ContentResolver, title: String): Map<String, Any?> {
        val values = ContentValues().apply {
            put(Calendars.ACCOUNT_NAME, ACCOUNT_NAME)
            put(Calendars.ACCOUNT_TYPE, ACCOUNT_TYPE)
            put(Calendars.OWNER_ACCOUNT, ACCOUNT_NAME)
            put(Calendars.NAME, title)
            put(Calendars.CALENDAR_DISPLAY_NAME, title)
            put(Calendars.CALENDAR_COLOR, CALENDAR_COLOR)
            put(Calendars.CALENDAR_ACCESS_LEVEL, Calendars.CAL_ACCESS_OWNER)
            put(Calendars.CALENDAR_TIME_ZONE, TimeZone.getDefault().id)
            put(Calendars.VISIBLE, 1)
            put(Calendars.SYNC_EVENTS, 1)
        }
        val created = resolver.insert(syncUri(Calendars.CONTENT_URI), values)
            ?: throw Refused("phone_calendar_failed", "The phone did not make the calendar.")
        return calendarRef(ContentUris.parseId(created))
    }

    private fun events(resolver: ContentResolver, calendarId: Long): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        resolver.query(
            syncUri(Events.CONTENT_URI),
            EVENT_COLUMNS,
            "${Events.CALENDAR_ID} = ?",
            arrayOf(calendarId.toString()),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) rows.add(eventRow(resolver, cursor))
        }
        return rows
    }

    private fun eventRow(resolver: ContentResolver, cursor: Cursor): Map<String, Any?> {
        fun text(column: String) = cursor.getString(cursor.getColumnIndexOrThrow(column))
        fun number(column: String): Long? = cursor.getColumnIndexOrThrow(column).let {
            if (cursor.isNull(it)) null else cursor.getLong(it)
        }

        val id = number(Events._ID)!!
        val start = number(Events.DTSTART) ?: 0L
        val zone = text(Events.EVENT_TIMEZONE) ?: ""
        val allDay = number(Events.ALL_DAY) == 1L
        return mapOf(
            "id" to id.toString(),
            "syncId" to text(Events._SYNC_ID),
            "title" to (text(Events.TITLE) ?: ""),
            "location" to (text(Events.EVENT_LOCATION) ?: ""),
            "notes" to (text(Events.DESCRIPTION) ?: ""),
            "start" to start,
            "end" to (number(Events.DTEND) ?: (start + durationMillis(text(Events.DURATION)))),
            "allDay" to allDay,
            "timeZone" to if (allDay) "" else zone,
            "rrule" to text(Events.RRULE),
            "excludedStarts" to excludedStarts(text(Events.EXDATE), zone),
            "reminderMinutes" to reminderMinutes(resolver, id),
            "originalId" to number(Events.ORIGINAL_ID)?.toString(),
            "originalStart" to number(Events.ORIGINAL_INSTANCE_TIME),
            "canceled" to (number(Events.STATUS) == Events.STATUS_CANCELED.toLong()),
            "dirty" to (number(Events.DIRTY) == 1L),
            "deleted" to (number(Events.DELETED) == 1L),
        )
    }

    private fun reminderMinutes(resolver: ContentResolver, eventId: Long): Int? = resolver.query(
        syncUri(Reminders.CONTENT_URI),
        arrayOf(Reminders.MINUTES),
        "${Reminders.EVENT_ID} = ?",
        arrayOf(eventId.toString()),
        "${Reminders.MINUTES} ASC",
    )?.use { if (it.moveToFirst() && !it.isNull(0)) maxOf(it.getInt(0), 0) else null }

    private fun saveEvent(resolver: ContentResolver, calendarId: Long, call: MethodCall): String {
        val start = call.argument<Number>("start")!!.toLong()
        val end = call.argument<Number>("end")!!.toLong()
        val allDay = call.argument<Boolean>("allDay") ?: false
        val rule = call.argument<String>("rrule")
        val values = ContentValues().apply {
            put(Events.CALENDAR_ID, calendarId)
            put(Events._SYNC_ID, call.argument<String>("syncId"))
            put(Events.TITLE, call.argument<String>("title") ?: "")
            put(Events.EVENT_LOCATION, call.argument<String>("location") ?: "")
            put(Events.DESCRIPTION, call.argument<String>("notes") ?: "")
            put(Events.DTSTART, start)
            put(Events.ALL_DAY, if (allDay) 1 else 0)
            put(
                Events.EVENT_TIMEZONE,
                if (allDay) "UTC" else call.argument<String>("timeZone")?.ifEmpty { null } ?: TimeZone.getDefault().id,
            )
            put(Events.DIRTY, 0)
            if (rule.isNullOrEmpty()) {
                put(Events.DTEND, end)
                putNull(Events.DURATION)
                putNull(Events.RRULE)
                putNull(Events.EXDATE)
            } else {
                putNull(Events.DTEND)
                put(Events.DURATION, "P${maxOf(end - start, 0L) / 1000}S")
                put(Events.RRULE, rule)
                val excluded = call.argument<List<Number>>("excludedStarts").orEmpty()
                if (excluded.isEmpty()) putNull(Events.EXDATE) else put(Events.EXDATE, exdate(excluded))
            }
        }

        val given = call.argument<String>("id")?.toLong()
        val id = if (given == null) {
            if (call.argument<Number>("originalStart") != null) {
                throw Refused("bad_event", "An exception can be changed but not made here.")
            }
            val created = resolver.insert(syncUri(Events.CONTENT_URI), values)
                ?: throw Refused("phone_calendar_failed", "The phone did not save the event.")
            ContentUris.parseId(created)
        } else {
            val updated = resolver.update(
                syncUri(ContentUris.withAppendedId(Events.CONTENT_URI, given)),
                values,
                "${Events.CALENDAR_ID} = ?",
                arrayOf(calendarId.toString()),
            )
            if (updated == 0) throw Refused("no_event", "That event is not in the Quark calendar.")
            given
        }

        resolver.delete(syncUri(Reminders.CONTENT_URI), "${Reminders.EVENT_ID} = ?", arrayOf(id.toString()))
        call.argument<Number>("reminderMinutes")?.let { minutes ->
            resolver.insert(
                syncUri(Reminders.CONTENT_URI),
                ContentValues().apply {
                    put(Reminders.EVENT_ID, id)
                    put(Reminders.MINUTES, minutes.toInt())
                    put(Reminders.METHOD, Reminders.METHOD_ALERT)
                },
            )
        }
        return id.toString()
    }

    // Deleting an exception's row would bring the occurrence it replaced
    // back, so an exception is canceled and its row stays.
    private fun deleteEvent(resolver: ContentResolver, calendarId: Long, call: MethodCall): Any? {
        val id = call.argument<String>("id")?.toLong() ?: return null
        val row = syncUri(ContentUris.withAppendedId(Events.CONTENT_URI, id))
        val inCalendar = "${Events.CALENDAR_ID} = ?"
        val calendar = arrayOf(calendarId.toString())
        if (call.argument<Number>("originalStart") == null) {
            resolver.delete(row, inCalendar, calendar)
        } else {
            val canceled = ContentValues().apply {
                put(Events.STATUS, Events.STATUS_CANCELED)
                put(Events.DIRTY, 0)
            }
            resolver.update(row, canceled, inCalendar, calendar)
        }
        return null
    }

    private fun acknowledge(resolver: ContentResolver, calendarId: Long, ids: List<String>): Any? {
        val clean = ContentValues().apply { put(Events.DIRTY, 0) }
        for (id in ids) {
            val row = syncUri(ContentUris.withAppendedId(Events.CONTENT_URI, id.toLong()))
            val calendar = arrayOf(calendarId.toString())
            resolver.delete(row, "${Events.CALENDAR_ID} = ? AND ${Events.DELETED} = 1", calendar)
            resolver.update(row, clean, "${Events.CALENDAR_ID} = ?", calendar)
        }
        return null
    }

    private fun utcStamp(pattern: String) =
        SimpleDateFormat(pattern, Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }

    private fun exdate(starts: List<Number>): String {
        val format = utcStamp("yyyyMMdd'T'HHmmss'Z'")
        return starts.joinToString(",") { format.format(it.toLong()) }
    }

    /**
     * The excluded starts in an `EXDATE` value, however the app that wrote it
     * spelled them: UTC (`20261225T090000Z`), a bare date, or wall-clock time
     * in a zone named up front (`TZID=Europe/Paris:20261225T100000`) or, with
     * none named, the event's own [eventZone].
     */
    private fun excludedStarts(value: String?, eventZone: String): List<Long> {
        if (value.isNullOrBlank()) return emptyList()
        val starts = mutableListOf<Long>()
        for (line in value.lines()) {
            val hasZone = line.trim().startsWith("TZID=") && line.contains(':')
            val zone = if (hasZone) line.trim().removePrefix("TZID=").substringBefore(':') else eventZone
            for (stamp in line.substringAfter(':').split(',')) {
                val text = stamp.trim()
                val format = when {
                    text.length == 8 -> utcStamp("yyyyMMdd")
                    text.endsWith("Z") -> utcStamp("yyyyMMdd'T'HHmmss'Z'")
                    else -> SimpleDateFormat("yyyyMMdd'T'HHmmss", Locale.US).apply {
                        timeZone = TimeZone.getTimeZone(zone.ifEmpty { "UTC" })
                    }
                }
                try {
                    format.parse(text)?.let { starts.add(it.time) }
                } catch (_: java.text.ParseException) {
                    // One stamp this cannot read does not lose the others.
                }
            }
        }
        return starts
    }

    /**
     * How long a `DURATION` value lasts. Android's own apps write seconds
     * (`P3600S`) and days (`P1D`); the standard form (`PT1H30M`) reads too.
     */
    private fun durationMillis(value: String?): Long {
        val match = value?.let {
            Regex("""P(?:(\d+)W)?(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?""").matchEntire(it.trim())
        } ?: return 0L
        val (weeks, days, hours, minutes, seconds) = match.groupValues.drop(1).map { it.toLongOrNull() ?: 0L }
        return ((((weeks * 7 + days) * 24 + hours) * 60 + minutes) * 60 + seconds) * 1000
    }
}
