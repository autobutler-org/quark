# Quark app widgets

<!-- cspell:ignore gcode -->

Everything reusable and presentational now lives in
[`packages/quark_widgets`](../../packages/quark_widgets/README.md), imported
through the single barrel `package:quark_widgets/quark_widgets.dart`. That
package's README is where you go to read a widget's API, and its
`examples/widget_gallery` renders every one of them with fake data over a theme
you can edit while it runs.

What is left here is the widgets that are still coupled to the app: they call
services, push routes, show snack bars, or read `AppSettings`. Each moves to
the package when its page is decoupled.

```text
lib/widgets/
  book_reader/
    book_lookup_overlay.dart    bottom dictionary sheet overlay (#4879):
                                QuarkBookLookupSheet wired to
                                BookLookupController with a dismiss barrier and
                                Errors.bookLookup wording; shared by EPUB and
                                PDF readers
    book_reader_body.dart       the reader's surface (#4842): QuarkBookView
                                fed from BookReaderController inside a
                                QuarkBookTapRegion, the disconnected view, or
                                the refusal; writes its sentences with Errors;
                                the QuarkBookScrubber, the "Back to"
                                QuarkBookBackChip (#4846), and the
                                QuarkBookNoteSheet over the page (#4877)
    book_reader_menu.dart       the bar's More menu: Download, Open with…, and
                                for a PDF on the web Open in the browser's
                                viewer; the PDF reader shares it (#4902)
    book_reader_picture.dart    a picture inside a book, fetched from
                                /books/part with the session's headers
    book_reader_refusal.dart    a protected, fixed-layout or damaged book:
                                Errors.bookRefusal with Download and Open with
    book_resume_notice.dart     quiet non-blocking notice when a book opens at
                                a newer place from another device, with Go back
    comic_reader_body.dart      the CBZ comic reader's surface (#4909):
                                QuarkComicView fed from ComicReaderController,
                                disconnected view, or refusal
    comic_reader_layout_menu.dart
                                the bar's Page layout menu for ComicLayoutMode
    comic_reader_page_view.dart one comic page image from memory bytes, loader,
                                or error with Retry
  books/
    add_to_collection_sheet.dart
                                the Add to collection sheet over the
                                collections controller; shows a message when
                                the Quark refuses a change
    book_collection_header.dart a collection's count, Rename and Delete
                                collection, above its books
    book_collection_name_dialog.dart
                                names a new collection or renames one; writes
                                its failure with Errors
    book_collections_body.dart  the Collections tab's grid, empty and error
                                states: reuses SlidesErrorView
    book_groups_body.dart       the Authors or Series tab's list, empty and
                                error states: reuses SlidesErrorView
    book_notes_body.dart        the Notes tab's list of marked books, empty
                                and error states: reuses SlidesErrorView
    book_cover_image.dart       a book's cover from the thumbnail cache, for
                                QuarkBookCover's coverBuilder
    book_details_sheet.dart     About this book: QuarkBookDetails over the
                                Books controller, writing its error with
                                Errors
    book_edit_dialog.dart       Edit details: QuarkBookEditDialog over the
                                Books controller, writing its failures with
                                Errors
    books_body.dart             the Books grid or list (QuarkBookGrid,
                                QuarkBookListRow): reuses SlidesErrorView,
                                which opens Settings and writes its sentence
                                with Errors
    books_insights_body.dart    the Insights tab body (#4918, #4919): optional
                                reading goals, weekly bars, streaks, right-now
                                book, finished books this year, privacy note,
                                and SlidesErrorView
    books_insights_menu.dart    the Insights bar's Settings menu: reading goals,
                                Keep my reading history, and Clear history
    books_reading_goals_card.dart
                                daily goal ring with quiet completion note and
                                yearly `"X of Y books"` progress on Insights
    books_sort_menu.dart        the bar's sort chip over BookSort
    books_view_toggle.dart      the bar's grid/list switch, one button on a
                                phone
    reading_goals_dialog.dart   sets, edits, or clears daily and yearly reading
                                goals; validates and words failures with Errors
    reading_insights_current_book_card.dart
                                the Right now card on Insights, formatting
                                active reading time with reading_duration
  calendar/
    ask_for_calendar_alerts.dart
                                asks whether this phone should alert for
                                reminders, then lets the phone ask (#4845)
    calendar_bar_bottom.dart    the Calendar page's second bar row: period,
                                Today, and the view switch folding to a menu
    calendar_body.dart          picks the view to show, with the reminder bar,
                                load states, and swipe to step
    calendar_deleted_events_dialog.dart
                                CalendarDeletedEventsList around
                                DeletedCalendarEventsController (#4828); writes
                                errors with Errors and shows restore feedback
    calendar_event_details_host.dart
                                CalendarEventDetails wired to delete
                                confirmation, household avatars, and past-event
                                photos (#4823, #4830)
    calendar_event_editor_host.dart
                                CalendarEventEditor around a
                                CalendarEditorController; asks scope for
                                repeating saves and deletes, confirms one-off
                                delete
    calendar_import_summary.dart
                                what an .ics import added and left out, and
                                why (#4880); data in, but app-side because its
                                sentences are the calendar's import copy
    calendar_print_dialog_host.dart
                                CalendarPrintDialog over what is on show,
                                then the printout (#4867); reads the
                                controller, the fonts and the print dialog
    calendar_search_bar.dart    the search strip under the Calendar bar
                                (#4825): QuarkSearchField requesting focus on
                                open, synced with the URL query parameter
    calendar_swipe_detector.dart
                                the sideways swipe that steps a span, by
                                distance or fling
    calendar_sync_dialog.dart   the phone calendar two-way sync controls
                                (#5485), the calendar link (CalendarLinkPanel,
                                #4872), the .ics import (#1151), and the
                                calendars the household follows (#4885); reads
                                the controllers, the clipboard and the file
                                picker
    phone_calendar_bulk_removal_card.dart
                                warning card in CalendarSyncDialog when the
                                bulk-wipe circuit breaker holds back a mass
                                deletion from the phone's Quark calendar, with
                                Restore to phone and Delete from Quark (#5485)
    phone_calendar_sync_section.dart
                                presentational Phone calendar section in
                                CalendarSyncDialog: Sync with this phone's
                                calendar, Sync now, scope switches, and
                                conflict/skipped-repeat notes (#5485)
    show_calendar_deleted_events.dart
                                opens Recently deleted as a sheet or a dialog
                                (#4828)
    show_calendar_event_details.dart
                                opens the read-first event details view as a
                                sheet or a dialog, launching place/link/phone
                                callbacks via url_launcher (#4823)
    show_calendar_event_editor.dart
                                opens that form as a sheet or a dialog
    show_calendar_followed_event.dart
                                opens a followed calendar's event to read, as
                                a sheet or a dialog (#4885)
    show_calendar_holiday_view.dart
                                opens a read-only public holiday to view as a
                                sheet or a dialog, with Add an event on this
                                day (#4887)
    show_calendar_print_dialog.dart
                                opens the print dialog
    show_calendar_sync_dialog.dart
                                opens the sync dialog
  chat/
    chat_search_bar.dart        the search field above the open channel's
                                messages (#2429); data in, callbacks out, but
                                app-side because only ChatPage uses it and its
                                copy is chat's on-device-search wording
    chat_search_results.dart    the saved messages a chat search matched
                                (#2429); data in, callbacks out, but app-side
                                because only ChatPage uses it
    chat_unlock_prompt.dart     the password prompt in place of chat while it
                                is locked (web after a reload)
    chat_alert_level_menu_item.dart
                                one alert level in the channel's settings menu
    chat_channel_header.dart    the open channel's name and topic, and its
                                settings menu
    chat_room_button.dart       the QuarkRoomButton of the open channel's voice
                                room (#5939), fed from ChatRoomController
    chat_in_voice_join_button.dart
                                the Join button on a direct message's "Ada is in
                                voice" (#5944), fed from ChatRoomController
    chat_room_avatar.dart       a UserAvatar for someone in a voice room, named
                                by ChatRoomController
    chat_room_pictures.dart     the QuarkRoomPictures over the open channel's
                                messages (#5845), fed from ChatRoomController
    show_chat_cameras_sheet.dart
                                opens the cameras of the voice room as a
                                QuarkCameraList fed from ChatRoomController
    show_chat_room_people_sheet.dart
                                opens who is in a voice room as a
                                QuarkRoomPanel fed from ChatRoomController
    show_chat_microphones_sheet.dart
                                opens the microphones of the voice room as a
                                QuarkMicrophoneList fed from ChatRoomController
    chat_channel_not_found.dart a link to a channel the account can't open,
                                in place of the messages; reads Errors
    chat_branch_pane.dart       the open side conversation (#4348) as a
                                QuarkBranchPanel fed from ChatController, with
                                its failed sends and edit bar; reads Errors
    chat_branch_list_sheet.dart the open channel's side conversations (#4351)
                                as a QuarkBranchList fed from ChatController;
                                reads Errors and ChatConfig
    chat_pinned_list_sheet.dart the open channel's pinned messages (#5498) as
                                a QuarkPinnedMessageList fed from
                                ChatPinsController; reads Errors
    chat_manage_areas_sheet.dart
                                hosts QuarkManageAreasList around
                                ChatController to create, rename, reorder and
                                confirm deleting household areas (#5536); reads
                                Errors
    chat_household_admin_sheet.dart
                                hosts QuarkChatAdminPanel around
                                ChatAdminController for channel health,
                                90-day activity, and member remedies (#5553);
                                reads Errors
    chat_transfer_ownership_dialog.dart
                                picks an active household account to receive
                                full Owner permissions on a named channel
                                (#5553); reads Errors
    chat_remove_member_channels_dialog.dart
                                confirms removing an account across non-default
                                named channels with optional ownership handover
                                (#5553); reads Errors
    chat_saved_list_sheet.dart  this account's saved messages (#3562) as a
                                QuarkSavedMessageList fed from
                                ChatSavedController; reads Errors
    show_add_household_emoji.dart
                                opens QuarkAddEmojiDialog, picks the picture
                                and adds it through ChatEmojiController
                                (#5366); reads Errors
    show_chat_nickname_dialog.dart
                                a QuarkNameDialog saving the account's
                                nickname through ChatNicknamesController
                                (#5422); reads Errors
    show_reaction_emoji_picker.dart
                                opens ChatEmojiPicker for a reaction, with
                                "Add emoji", following ChatEmojiController
                                (#5433)
    show_chat_plan_editor.dart  opens CalendarEventEditorHost as a sheet or a
                                dialog, saves the event through
                                ChatPlansController and posts it through
                                ChatController (#5639); reads AppSettings
                                and Errors
    show_chat_poll_editor.dart  opens QuarkPollEditor as a sheet or a dialog
                                and posts through ChatController (#3894)
    show_chat_poll_export.dart  asks a poll export's format and destination;
                                the package has no export dialog (#3894)
    show_chat_deliver_later_sheet.dart
                                opens QuarkChatScheduleSheet for Deliver later
                                presets and custom date/time (#5499)
    show_chat_remind_me_sheet.dart
                                opens QuarkChatScheduleSheet for private
                                on-device message reminders (#5500)
    chat_due_reminder_banner.dart
                                top-of-Chat banner when an on-device message
                                reminder comes due, with Open message and
                                Dismiss (#5500)
    chat_system_notice_banner.dart
                                subtle latest-notice banner above a channel's
                                timeline labeled Not end-to-end encrypted,
                                opening System notices on tap (#5551)
    chat_system_notices_sheet.dart
                                the open channel's local Quark system notices
                                as a QuarkChatSystemNoticeList fed from
                                ChatSystemNoticesController (#5551); reads
                                Errors
    chat_notice_settings_sheet.dart
                                admin household system notice configuration
                                sheet hosting QuarkChatNoticeSettingsForm over
                                ChatSystemNoticesController (#5551); reads
                                Errors
  code_viewer/
    code_viewer_body.dart       QuarkCodeViewer fed from a
                                CodeViewerController; reads AppSettings for
                                the disconnected state and writes its
                                sentences with Errors
  feeds/                        the Feeds reader panes and dialogs (#3716);
                                FeedLibraryPane, FeedEntryListPane, and
                                FeedArticlePane take callbacks/data without
                                owning services directly, while FeedsPage wires
                                FeedsController, FeedOfflineCache, and
                                FeedsService.fetchEntryImage
    feed_article_content.dart   pure-Dart sanitized HTML renderer; opens links
                                externally and loads `<img data-quark-image>`
                                via Quark's authenticated proxy
    feed_article_pane.dart      editorial reading column + Open original action
    feed_article_table.dart     horizontally scrollable HTML table widget
    feed_dedupe_anomaly_banner.dart calm banner when GUID regeneration suppressed notifications
    feed_details_disclosure.dart interactive `<details>`/`<summary>` toggle
    feed_edit_dialog.dart       rename/move folder/notify mode/publish groups dialog
    feed_entry_list_pane.dart   scoped entry list, filter pills, status banners
    feed_entry_row.dart         article row with unread contrast & 48dp toggles
    feed_failing_banner.dart    warning callout for failing feeds + retry sync
    feed_folder_section.dart    collapsible folder group & Mark folder read
    feed_hidden_section.dart    collapsed list of hidden published feeds + Show
    feed_library_pane.dart      smart views, alphabetical folders, unfiled feeds
    feed_library_row.dart       feed row with unread/failing badges & menu
    feed_offline_banner.dart    subtle banner for cached offline reading
    feed_opml_import_dialog.dart pick -> preview -> partial-failure-safe OPML import dialog
    feed_opml_item_row.dart     one OPML outline entry row with status & reason
    feed_proxied_image.dart     authenticated `Image.memory` proxy or per-feed
                                block placeholder
    feed_publish_groups_field.dart group picker an admin publishes a feed with
    feed_subscribe_dialog.dart  subscribe by URL + 409 candidate chooser
    feeds_layout.dart           wide 3-pane `QuarkResizablePane` / narrow drill-down
  file_browser/
    file_browser_view.dart      lists files, calls FilesService; keeps the
                                caller's snapshot listing (#1781) on screen
                                until the future answers or the Quark is
                                unreachable, via connection_error utils
    file_tree/                  wide-screen tree split view (#3242):
                                FileBrowserSplitView (QuarkResizablePane +
                                FileTreePanel + EmbeddedFileViewer); the
                                panel maps FileTreeController into the
                                package's QuarkFileTree (#328) and supplies
                                FileMenu, device colors, AppSettings, and
                                Errors
    file_top_bar.dart           Files' QuarkAppBar: holds the inline search
                                state and takes the app's StorageDevice
    file_top_bar/               its parts, on the package bar buttons
    file_sort_view_row.dart     a phone's FileSortViewBar that opens
                                FileSortViewSheet, mapping the app's
                                SortColumn and StorageDevice into it
    file_storage_footer.dart    capacity row for the drives in view, scoped
                                by file_storage_footer_scope.dart from the
                                app's StorageDevice and HealthStatus
    file_tag_filter_sheet.dart  FileTagFilterPicker host (#337): toggles tags
                                on FileTagsController to filter Files
    file_tag_sheet.dart         PhotoTagEditor host for one file/folder or a
                                selection (#337): applies through
                                FileTagsController and words failures with Errors
    file_tags_manage_sheet.dart PhotoTagList host for Files (#337): renames in a
                                QuarkNameDialog, confirms a removal, and calls
                                FileTagsController
    files_welcome_card.dart     WelcomeCard wired to AppSettings: the greeting
                                on the Files landing after setup or sign-in
    folder_explainer.dart       WelcomeCard saying what users, groups and
                                groups/everyone are for; reads the path utils
    recent_files_section.dart   calls FilesService
    continue_watching_section.dart
                                ContinueWatchingRow fed by
                                PlaybackPositionService (#2985)
    new_file_dialog.dart        one-line wrapper that pops NewFileDialog
    upload_conflict_prompt.dart pops UploadConflictDialog and holds the
                                "do the same for the rest" tick while it is open
    voice_memo_sheet.dart       opens VoiceMemoRecorderPanel in a sheet around
                                a VoiceMemoController, which records from the
                                microphone and uploads into the folder (#4930)
  file_versions/
    file_versions_sheet.dart    opens FileVersionsPanel around a
                                FileVersionsController for one file (#2992);
                                refreshes through AutoRefreshMixin, confirms a
                                restore or a delete, prompts for a version
                                name, and pushes the read-only viewers for a
                                preview or FileVersionComparePage for a
                                comparison; reads Errors and AppSettings
    folder_versions_sheet.dart  opens VersionRetentionPanel around a
                                VersionRetentionController for one folder
                                (#4713); confirms a save that removes versions
                                and reads Errors
    version_compare_image.dart  one side of an image comparison: Image.memory
                                or SvgPicture over a checkerboard; reads Errors
    version_document_view.dart  a Word, ODT or RTF version in QuarkDocumentView,
                                pictures through DocumentViewerImage from the
                                same version (#4738)
    version_qdoc_view.dart      a .qdoc version on the editor's read-only
                                DocumentPageFrame (#4715); reads AppSettings
    version_qsheet_view.dart    a .qsheet version in DataSheet with typed edits
                                refused and SheetTabStrip.readOnly; holds the
                                tabs' DataSheetControllers
    version_qslide_view.dart    a .qslide or PowerPoint version's slides on
                                SlideCanvas.readOnly; fetches pictures through
                                FilesService media URLs, or the previews part
                                URL for a PowerPoint version's own
  gcode_viewer/
    gcode_viewer_body.dart      QuarkGcodeViewer fed from a
                                GcodeViewerController; reads AppSettings
                                for the disconnected state and writes its
                                sentences with Errors
  hosts/
    change_host_address_dialog.dart explicit re-pairing dialog for changing a
                                saved Quark's address and confirming any new
                                Quark ID (#4873); calls IdentityService and
                                AuthService probes
    emulator_loopback_hint.dart the line under an Add Quark address field
                                suggesting 10.0.2.2 for localhost; reads
                                AppSettings.normalizeHostAddress and
                                utils/emulator_loopback
    review_quark_id_dialog.dart ConfirmDeleteDialog comparing a forgotten
                                Quark's new Quark ID beside its previous ID
                                (#4873); reads Errors copy
  jobs/
    job_finish_announcer.dart   shows a snack bar for every job JobsController
                                announces finished, and navigates its action
  layout/
    account_sheet/
      account_dot.dart          accountDotShown, when the phone's account
                                button wears its dot
      app_account_button.dart   AppAccountButton, QuarkAccountButton and
                                QuarkAccountSheet wired to the controllers,
                                AppSettings and the router
    app_bar_trailing_host.dart  provides the QuarkAppBarTrailing scope with
                                AppThemeToggle, a ConnectionSheetButton fed by
                                ConnectionController, a JobsBadge fed by
                                JobsController and a NotificationsBell fed by
                                NotificationsController, and an
                                AppAccountButton for a phone's bar
    remote_access_banner.dart   the pause banner's neighbors for the connection
                                service (#5660), over ConnectionController
    app_drawer.dart             AppDrawer, QuarkDrawer wired to the router
    chrome_app_bar.dart         ChromeAppBar, a drill-down page's AppBar under
                                QuarkChrome; not coupled, a candidate for the
                                package
    connection_sheet.dart       ConnectionStatusView with the remote access
                                status read from RemoteAccessService
    connection_sheet_button.dart
                                ConnectionIndicator that opens ConnectionSheet
                                and navigates to Settings › Network
    demo_mode_banner_host.dart  DemoModeBannerHost, the demo mode banner and its
                                Exit demo over every page; reads AppSettings
                                and wraps the app's navigator once, so it stays
                                with `main`
    dismiss_keyboard_on_tap_outside.dart
                                DismissKeyboardOnTapOutside, closes a phone's
                                keyboard on a tap outside the focused field;
                                wraps the app's navigator once, so it stays
                                with `main`
    embedded_file_pane_scope.dart
                                InheritedWidget telling viewers and editors
                                they sit inside the Files tree split pane (#3242)
    embedded_file_viewer_header.dart
                                compact header for an embedded viewer/editor:
                                tree toggle, icon, title, actions, download,
                                and open-full-page button
    file_library_page.dart      FileLibraryPage, the Docs, Sheets and Slides
                                page: bar, create chip, FileTypeSearchBar and
                                listing; holds AppDrawer
    file_route_chrome.dart      FileRouteChrome, the scaffold of a viewer or
                                editor opened at its file URL: file name,
                                Back that leaves the file route, LeavePopScope
                                and the theme toggle around the page's actions
    file_viewer_chrome.dart     FileViewerChrome, the scaffold of a pushed
                                viewer: file name, an optional closer in place
                                of Back, and the theme toggle
    file_viewer_unavailable.dart
                                FileViewerUnavailable, a viewer's chrome around
                                why the file could not be opened and Go back;
                                reads Errors
    leave_pop_scope.dart        LeavePopScope, a system back on a page opened
                                at its own URL leaves instead of closing the
                                app; tied to the router's history
    chat_voice_bar.dart         ChatVoiceBar, the same bar fed by
                                ChatVoicePlayerController
    chat_room_bar.dart          ChatRoomBar, the QuarkRoomBar of the voice room
                                this device is in, fed by ChatRoomController
    music_player_bar_host.dart  MusicPlayerBarHost, the MusicMiniPlayer bar
                                under every page fed by MusicPlayerController,
                                or ChatVoiceBar during a voice message, with
                                ChatRoomBar above it in a voice room;
                                wraps the app's navigator once, so it stays
                                with `main`
    small_video_host.dart       SmallVideoHost, the QuarkFloatingWindow over
                                every page showing VideoWindowController's
                                video (#5840), or RoomPictureWindow; wraps the
                                app's navigator once, so it stays with `main`
    room_picture_window.dart    RoomPictureWindow, the same window with the
                                camera of whoever talks in the voice room
                                (#5845), fed by ChatRoomController
    startup_loader.dart         StartupLoader, the app `main` paints while
                                the saved settings are slow to load; a whole
                                MaterialApp, so it stays with `main`
    theme_toggle_button.dart    AppThemeToggle, ThemeToggleButton wired to AppSettings
  login/
    active_host_card.dart       the active Quark from AppSettings, with the
                                button that expands the host list
    confirm_legacy_downgrade_dialog.dart
                                confirms before sending a raw secret when a
                                previously keyed Quark asks for `legacy` or
                                `legacyRecovery` (#2784)
    host_switcher.dart          ActiveHostCard plus the inline HostManager,
                                shared by the login and setup pages
    try_demo_button.dart        TryDemoButton, starts demo mode from sign-in;
                                not coupled, a candidate for the package
  document_viewer/
    document_viewer_body.dart   QuarkDocumentView fed from a
                                DocumentViewerController; reads AppSettings
                                for the disconnected state and writes its
                                sentences with Errors
    document_viewer_image.dart  a picture inside a document, loaded from the
                                previews part endpoint through
                                previewPartUrl
    document_convert_conflict_dialog.dart
                                asks whether to open or replace the .qdoc
                                that "Open as Quark doc" found already there;
                                pops a route
    document_converted_dialog.dart
                                lists what the converted .qdoc left out and
                                offers to open it; pops a route
  presentation_viewer/
    presentation_viewer_body.dart
                                QuarkPresentationView fed from a
                                PresentationViewerController; draws slides on
                                SlideCanvas.readOnly with SlideImage, reads
                                AppSettings for the disconnected state, and
                                writes sentences with Errors
    presentation_imported_dialog.dart
                                lists what "Open as Quark slides" left out and
                                offers to open the .qslide; pops a route
  setup/
    drive_restore_offer.dart    the setup page's backup-drive offer (#5393):
                                polls DriveRestoreController for drives and
                                opens the restore wizard through the router
  workbook_viewer/
    workbook_viewer_body.dart   QuarkWorkbookView fed from a
                                WorkbookViewerController, drawing the active
                                sheet in a read-only DataSheet; reads
                                AppSettings for the disconnected state and
                                writes its sentences with Errors
    workbook_convert_conflict_dialog.dart
                                asks whether to open or replace the .qsheet
                                that "Open as Quark sheet" found already
                                there; pops a route
  markdown_viewer/
    markdown_viewer_body.dart   QuarkMarkdownView fed from a
                                MarkdownViewerController; reads AppSettings
                                for the disconnected state and writes its
                                sentences with Errors
    markdown_viewer_diagram.dart
                                a ```mermaid block drawn as a diagram in a
                                MermaidFrame, or its source with a sentence
                                from Errors when it cannot be drawn
    markdown_viewer_image.dart  an image in a Markdown file: calls
                                FilesService for one on the Quark, and holds
                                a remote one behind a "Load remote image"
                                button
    mermaid_frame.dart          the page that draws a diagram, embedded: an
                                iframe on web, a web view on iOS and Android
                                (platform view, so it cannot be a package
                                widget)
  model_viewer/
    model_viewer_body.dart      QuarkModelViewer fed from a
                                ModelViewerController; reads AppSettings
                                for the disconnected state and writes its
                                sentences with Errors
  montage/
    montage_photo_image.dart    a photo in the collage or animated GIF
                                editor (#4190): its preview, turned by the
                                user's rotation; reads the app's
                                MontagePreview
  notifications/
    notification_copy.dart      the title, body and Settings label of each
                                notification type; the Quark sends no text
    notification_preferences_card.dart
                                one switch per notification type, read and
                                saved through NotificationsController
    notifications_bell.dart     the top bar's bell: counts
                                NotificationsController's entries and opens
                                NotificationsList in a sheet
    notifications_list.dart     the sheet's rows, each opening its
                                notification's route; reads the controller
  photo_locations/              the Locations view (#3557); each draws a flutter_map
                                map, whose tile layer the package does not
                                depend on, or reads AppSettings
    location_cluster_list.dart  the List alternative to the map, one row per
                                cluster
    location_cluster_marker.dart
                                a cluster's thumbnail marker and count badge
    location_photos_pane.dart   the chosen cluster's PhotoGrid, with Add to
                                album
    locations_summary.dart      "N of M photos have a location" under the view
    photo_locations_layout.dart split pane on a wide screen, bottom sheet on a
                                phone
    photo_locations_map.dart    the map: tiles, markers, keyboard zoom and pan
    photo_map_attribution.dart  the OpenStreetMap attribution every map shows
    photo_map_preview.dart      the viewer info panel's still map
    photo_map_settings.dart     the Settings section: PhotoMapSetting fed
                                by PhotoMapSettingsController, which saves
                                to the account and hands AppSettings the
                                photo map it gets
    photo_map_tile_layer.dart   the tile source the user chose, with the
                                Quark's session sent only to the Quark
  photos/
    add_to_album_sheet.dart     AlbumPickerSheet host for a photo in an album
                                view: calls AlbumService, shows snack bars
    guest_upload_sheet_host.dart
                                opens GuestUploadSheet around a
                                GuestUploadController for one owned album,
                                wiring clipboard copy, confirmation, and
                                Errors.guestUpload (#4183)
    photo_comments_sheet_host.dart
                                opens PhotoCommentsPanel around a
                                PhotoCommentsController for one photo of a
                                shared album, confirming a delete and
                                writing errors with Errors.message (#4182)
    phone_backup_offer_card.dart
                                the WelcomeCard over the Photos grid that
                                turns phone backup on or is dismissed for
                                good (#5571); reads
                                PhoneBackupOfferController
    phone_backup_pending_line.dart
                                the banner over the Photos grid counting
                                the phone's photos not on the Quark yet
                                (#4452); reads PhoneBackupController, and a
                                tap pushes the list of them
    phone_backup_status_line.dart
                                the line under the Photos bar saying where
                                phone backup stands (#4162); reads
                                PhoneBackupController, and a tap pushes the
                                Phone backup screen (#4166)
    phone_backup_thumbnail.dart the phone's own thumbnail of a failed or
                                pending item on the Phone backup screens
                                (#4166, #4452); asks
                                PhoneBackupController for it
    photo_filter_sheet.dart     PhotoFilterPicker host (#3567): favorites and
                                the account's tags, setting PhotosController's
                                filter; reads PhotoTagsController
    photo_folders_note.dart     the line under the Photos bar saying the
                                photo folders setting leaves folders out
                                (#4172); data in, callback out
    photo_index_status_section.dart
                                PhotoIndexStatusPanel host above duplicates:
                                reads AppSettings.isAdmin, words errors with
                                Errors, owns PhotoIndexController
    photo_library_nav.dart      PhotoLibrarySidebar fed from PhotosController:
                                the wide pane and the phone picker's body
    photo_library_sheet.dart    the phone's Library picker sheet (#4149);
                                listens to PhotosController
    photo_tag_sheet.dart        PhotoTagEditor host for one photo or many
                                (#3567): applies through PhotoTagsController
                                and words failures with Errors
    photo_tags_manage_sheet.dart
                                PhotoTagList host: renames in a
                                QuarkNameDialog, confirms a removal, and
                                words failures with Errors
    show_photo_location_dialog.dart
                                PhotoLocationDialog host (#4175) for one
                                photo or a selection: applies through
                                PhotoLocationController and words failures
                                with Errors
  settings/
    ask_for_mobile_data_backup.dart
                                asks once whether phone backup may use mobile
                                data (#5565), from Settings and an invitation
    backup_reminder_setting_section.dart
                                BackupReminderSetting fed from
                                BackupReminderController, which talks to the
                                phone (#5572)
    calendar_alerts_setting_section.dart
                                CalendarAlertsSetting fed from
                                CalendarAlertsController, which talks to the
                                phone (#4845)
    calendar_holidays_setting_section.dart
                                CalendarHolidaysSettings fed from
                                CalendarHolidaysController for household
                                holiday countries and personal visibility
                                (#4887)
    chat_alerts_setting_section.dart
                                ChatAlertsSetting fed from
                                ChatAlertsController, which talks to the
                                phone and the Quark (#2427)
    chat_nickname_setting_section.dart
                                the account's chat nickname (#5386): a row,
                                and the dialog in chat/ to change it
    calendar_color_setting.dart hosts CalendarPersonColors around
                                CalendarColorsController (#4838): the
                                account's calendar color, and everyone's for
                                an admin, saved through CalendarService
    change_password/
      change_password_dialog.dart
                                the current password and the new one twice;
                                data in, callbacks out, app-side for now
                                because its checks read Errors
      change_password_field.dart
                                one of that dialog's password fields, with
                                its show and hide toggle
    connect_device_section.dart hosts ConnectDevicePanel around
                                ConnectDeviceController (#3217): the Network
                                tab's address, QR code, link and Quark ID,
                                copied through the app's clipboard, absent
                                on a Quark too old to say
    hostname_field.dart         the device name field and its Rename button;
                                data in, callbacks out, app-side for now
                                because it checks names with hostname_rules
    hostname_section.dart       hosts HostnameField around HostnameController:
                                the admin's device name card on the Network
                                tab and on setup's last step, absent on a
                                Quark that can't be renamed
    kept_albums_setting.dart    the albums kept on this phone (#4222): each
                                one's size and download state, and Remove;
                                listens to KeptAlbumsController
    new_event_reminder_setting_section.dart
                                the General tab's Remind me before new
                                events (#4850): hosts the package
                                NewEventReminderSetting around
                                NewEventRemindersController
    morning_summary_section.dart
                                the General tab's Morning summary section
                                (#4852): hosts MorningSummarySetting over
                                MorningSummaryController and opens the time
                                picker
    offline_map_section.dart    the Updates tab's Offline map card (#4278):
                                the installed region, the region list,
                                Download or Update and Remove, and the
                                download's progress; drives
                                OfflineMapController, words errors with Errors
    computer_backup_section.dart
                                the This device section's Back up folders from
                                this computer (#5574), in the desktop apps: maps
                                ComputerBackupController onto the package
                                ComputerBackupPanel, asks before turning off
                                or removing a folder, opens the Upload to
                                device sheet, the rename dialog and
                                ComputerBackupSkippedDialog, and words errors
                                with Errors
    computer_backup_status_section.dart
                                the account's other computers (#5579): maps
                                ComputerBackupStatusController onto the package
                                BackupStatusCard and asks before removing one
    phone_backup_section.dart   the General tab's Phone backup section
                                (#4162): the switch, storage device, phone
                                name, Wi-Fi only, and Only while charging
                                where it runs closed (#4164, #4165); drives
                                PhoneBackupController, opens the Upload to
                                device sheet and PhoneFreeUpDialog, words
                                errors with Errors, and pushes the Phone
                                backup screen (#4166)
    phone_free_up_dialog.dart   Free up space on this phone (#4168): the
                                scope, the favorites switch, the one
                                confirmation and what was removed; drives
                                PhoneFreeUpController, words errors with
                                Errors
    lyrics_lookup_setting_section.dart
                                the Apps tab's Online lyrics section, admins
                                only: hosts LyricsLookupSetting over the
                                LyricsLookupSettingController, words errors
                                with Errors
    photo_folders_setting.dart  the General tab's Folders in Photos section
                                (#4172): the mode, the folders and Add
                                folder; drives PhotoFoldersController and
                                opens ExportFolderDialog
    shared_library_setting.dart the General tab's Shared library section
                                (#4181), admins only: the switch and Choose
                                who; drives SharedLibraryController
    vault_autofill_quicktype_setting.dart
                                the Apps tab's opt-in iOS keyboard login
                                suggestions switch (#3599); drives
                                VaultAutofillQuickTypeController and words
                                failures with Errors
    photo_cache_setting.dart    the General tab's photo cache section
                                (#4221): its size, the preview budget and
                                "Clear cached photos"; reads PhotoDiskCache
                                and saves the budget through AppSettings
    restart_quark_section.dart  hosts RestartController: the restart button
                                and the wait until the device or the Quark
                                is back; asks through utils/confirm_restart
    reset_quark_section.dart    hosts AccountActionsController: the admin's
                                Reset this Quark entry at the end of the
                                Updates tab's Maintenance group, its dialog,
                                and the trip to setup or login
    remote_access/              remote access diagnostics (#3613): app-side
                                hosting for phone and Quark diagnostic
                                sections that read
                                RemoteAccessDiagnosticsController and show
                                snack bars
      remote_access_diagnostics_card.dart
                                a collapsed card of remote access
                                diagnostics: rows, Test connection and
                                Copy report buttons; data in, callbacks out
      phone_remote_diagnostics_section.dart
                                this phone's remote access diagnostics:
                                paired status, paused state, re-pair on hold,
                                pairing and route; hosts
                                RemoteAccessDiagnosticsCard around
                                RemoteAccessDiagnosticsController
      quark_remote_diagnostics_section.dart
                                the Quark's remote access diagnostics: whether
                                remote access is turned on, whether it is
                                connected, setup, last error; hosts
                                RemoteAccessDiagnosticsCard around
                                RemoteAccessDiagnosticsController
      diagnostic_row_tile.dart  one diagnostic row: the label and value;
                                data in, callbacks out, app-side because it
                                takes the app's DiagnosticRow model
    opds_setup_section.dart     hosts OpdsSetupController around
                                OpdsSetupSectionCard, OpdsSetupCreateDialog,
                                and OpdsSetupRevealDialog: reading app OPDS
                                device passwords with one-time reveal, setup
                                guides, and confirmed removal (#4921); with
                                DeviceAppSetupConfig.musicApps it is the
                                Music player apps card (#5424)
    network_drive_section.dart  hosts NetworkDriveController around
                                NetworkDriveSwitchCard: whether the network
                                drive is on, an admin's switch, and, while on,
                                OpdsSetupSection with
                                DeviceAppSetupConfig.networkDrive for the
                                device passwords and WebdavMountGuideCard with
                                the Quark's addresses and USB drives (#5442)
    webdav_mount_guide_card.dart
                                the steps to connect a Mac, Windows PC, Android
                                phone or Linux desktop to the network drive,
                                with copyable addresses for each way of
                                reaching the Quark; app-side because it copies
                                to the clipboard itself
    sessions_section.dart       hosts SessionsController: the account's sessions,
                                signing one out or all the others, each
                                behind a confirmation
    share_links_section.dart    hosts ShareLinksController around ShareLinksCard:
                                expiring public share links with copy, extend,
                                and confirmed removal (#1338)
    ssh_access_section.dart     hosts SshAccessPanel around SshAccessController,
                                with its confirmation and key dialogs
  pdf_viewer/
    pdf_bytes_view.dart         a PDF in memory drawn by pdfrx, for a version
                                preview or comparison (#4715), and the
                                pdfViewerParams every pdfrx view shares;
                                reads Errors
    pdf_reader_body.dart        the PDF reader's surface (#4902): the pages in
                                a QuarkBookTapRegion, the
                                BookResumeNotice and a page-by-page
                                QuarkBookScrubber, fed from PdfReaderController
  sharing/
    show_share_sheet.dart       opens QuickShareSheet for a file or folder,
                                with ShareSheet folded inside it, or ShareSheet
                                alone for a chat channel's members, around a
                                ShareController for the ShareTarget; confirms owner changes
                                and, for a channel, key-rotating ones; for a
                                folder, publishes it through SiteController;
                                showSendSheet sends a selection to another app
    share_file_button.dart      Share in the bar of a page showing one file,
                                which FileRouteChrome adds; saves unsaved edits
                                first
  slides/
    chart/                      charts (#1160): the kind picker with live
                                previews, the Edit data dialog (reads the
                                clipboard, writes errors with Errors, applies
                                through SlideEditorController), the series
                                colors menu, the title field and the
                                properties section
    import/                     importing a PowerPoint file: the Slides
                                bar's Import row, the progress and summary
                                dialogs, and importPowerPointAndOpen, which
                                writes errors with Errors and opens the new
                                presentation through the router
    insert/                     picking a picture for a slide, or a
                                PowerPoint file to import: the Quark folder
                                browser (lists through an injected function)
                                and the upload progress strip
    properties/                 the properties panel and its fields: reads
                                SlideEditorController and calls its commands
    theme/                      the theme and layout pickers (#1163):
                                SlideThemePicker and SlideLayoutPicker are
                                data in, callbacks out; SlideThemeControl,
                                SlideLayoutControl and SlidePickerMenuButton
                                (theme, layout and transition) read
                                SlideEditorController and call its commands
    transition/                 the transition picker (#1164): its kind,
                                direction and length fields, the preview
                                stage and the thumbnail marker are data in,
                                callbacks out; SlideTransitionControl reads
                                SlideEditorController and calls its commands,
                                and SlidePickerMenuButton opens it
    toolbar/                    the slide toolbar: SlideToolbarActions maps
                                the controller into choices, the rows and
                                phone menus draw them; SlideToolbarGroup is
                                the registry of formatting groups. On a
                                phone, SlidePhoneBottomToolbar and the bar's
                                SlideEditorMoreMenu read
                                SlideEditorController and call its commands
    shortcuts/                  the keyboard shortcuts dialog (searchable, key
                                caps per platform) from lib/utils/
                                slide_shortcuts.dart, and SlideShortcutsHelp,
                                which opens it on ? and F1
    slide_editor_body.dart      the slide editor under its bar: reads
                                SlideEditorController and calls its commands
    slide_editor_bar_bottom.dart
                                the editor's zoom row, from the controller
    slide_editor_canvas.dart    the package's SlideCanvas bound to the
                                controller's document, selection and zoom
    slide_editor_shortcuts.dart the editor's undo and redo keys
    slide_image.dart            a slide picture from the authenticated
                                download URL, with loading and error states
    slide_save_status.dart      the editor's save chip, from SlideSaveState
    slides_body.dart            the Slides list: its rows open editors through
                                ContentResultTile's router call
    slides_error_view.dart      opens Settings from the disconnected view and
                                writes its sentence with Errors
    slide_panel.dart            the slide panel, slide_thumbnail.dart its rows
    slide_thumbnail.dart        drawn by a read-only SlideCanvas: data in,
                                callbacks out, app-side while it sizes itself
                                to the editor's split and takes the app's
                                image builder
  system/
    health_tab.dart             Settings' sections for the whole Quark: each loads and
    people_tab.dart             refreshes itself through its service or
    storage_tab.dart            controller, and reports whether it is
    network_tab.dart            refreshing to the page's app bar. People,
    maintenance_tab.dart        Network and Maintenance came from the Users
    jobs_tab.dart               page and Settings (#4152)
    beta_features_list.dart     Maintenance's beta switches, the package
                                FeatureFlagTile over the app's FeatureFlag
    drive_restore_panel.dart    Storage's restore status and Backup Key row
                                (#5393): polls DriveRestoreStatusController
                                and opens the reveal dialog
  thumbnails/
    backfilling_thumbnail.dart  builds a Quark thumbnail and, when it fails,
                                asks ThumbnailBackfill to render and upload one
  users/
    household_sheet_dialog_host.dart
                                HouseholdSheetDialog over HouseholdSheetController
                                (#5224); loads Quark details, builds the one-page
                                PDF with Geist fonts and opens the print dialog
    show_household_sheet_dialog.dart
                                opens HouseholdSheetDialogHost from Settings ›
                                People (#5224)
    user_avatar.dart            UserAvatar, a QuarkAvatar showing an account's
                                picture from UsersService.avatarUrl
    activity_section.dart       ActivityList over ActivityController (#5448): the
                                audit log as sentences from ActivityText, for
                                Settings › Account and Settings › People
    recent_decisions/
      recent_decisions_list.dart  Settings › People's approved and denied account
      recent_decision_row.dart    requests, one row each; reads the app's
                                  AccountRequestDecision and formatRelative
  recovery_phrase/
    add_recovery_phrase_offer.dart
                                the offer to add a recovery phrase to vault
                                and chat keys (#3530): shows a button that
                                opens AddRecoveryPhraseDialog; reads
                                RecoveryPhraseController and Errors for
                                error text, shows a snack bar once added
  vault/
    vault_autofill_linked_apps.dart
                                native Android apps linked to a vault entry
                                (#3601), with a plain-words Unlink action;
                                reads the app's VaultAndroidApp model
    vault_bar_bottom.dart       the unlocked vault's second bar row (#3589):
                                New entry, New folder, Import and Export,
                                collapsing into a "Manage" menu on a narrow
                                bar; wider than a phone only (#4234)
    vault_create_sheet.dart     the rows of the sheet a phone's + opens
                                (#4234): New entry, New folder and Import;
                                app-side for its showQuarkSheet route
    vault_entry_page.dart       one entry over the vault page (#3461): the
                                package VaultEntryDetails or VaultEntryForm,
                                saving and deleting through VaultController,
                                copying through the clipboard and confirming
                                a delete; pops itself when the vault locks
    vault_error_view.dart       the vault page's load failure, with Retry
    vault_export_menu.dart      the Export chip and its format menu, or a
                                phone bar's More chip; takes the app's
                                VaultExportFormat
    vault_start_over_dialog.dart
                                asks for the login password before the vault
                                is deleted (#3615); app-side for the app's
                                ConfirmPasswordField
  videos/
    theater_artwork.dart        a tile's poster, else the video's frame
                                through BackfillingThumbnail (#4709)
    videos_body.dart            Movies and TV TheaterGrids under the
                                ContinueWatchingRow, reading
                                TheaterController and Errors
    videos_show_body.dart       a show's TheaterSeasonList, reading
                                TheaterController and Errors
  video_viewer/
    convert_video.dart          runs TranscodeDialogHost, queues the job and
                                shows its snack bar; the viewer and Files share it
    transcode_dialog_host.dart  hosts TranscodeDialog around an injected
                                formats loader
    chapter_sheet.dart          hosts ChapterList in a bottom sheet over a
                                VideoChaptersController and seeks the player
                                to the chapter picked (#4711)
    subtitle_sheet.dart         hosts SubtitleSettingsPanel in a bottom sheet
                                over a SubtitleController, and shows a snack
                                bar when a pick fails (#4710)
  content_result_tile.dart      one docs/sheets/slides content search hit; pushes the
                                editor its extension names
  doc_sheet_body.dart           the Docs or Sheets list and content search
                                results, fed by DocSheetListingController:
                                reads AppSettings and pushes Settings from the
                                disconnected view
  doc_sheet_kind.dart           the words, icons and keys that tell the Docs
                                and Sheets bodies apart
  doc_sheet_tile.dart           one doc, sheet or slides row, shared by filename and
                                content matches so they look alike (#2272)
  music/                        the Music pages' parts (#3283): the library
                                body, its tab lists over the package's music
                                tiles, the genre filter, the load state, and
                                MusicCover (ThumbnailCacheManager.image);
                                the track list's "Play next" and "Add to
                                queue" change PlayQueueController and show a
                                snack bar (#2983)
  audio_player/
    add_bookmark_dialog.dart    hosts QuarkNameDialog to note a bookmark,
                                stored through the AudioBookmarksController
                                (#4931)
    audio_bookmarks_sheet.dart  hosts MusicBookmarkList in a bottom sheet over
                                the AudioBookmarksController, seeking the
                                player (#4931)
    audio_chapters_panel.dart   hosts MusicChapterBar over the
                                VideoChaptersController, at the player's
                                position, seeking it (#2984)
    audio_compact_controls.dart hosts MusicCompactPlaybackBar over the
                                MusicEngine, anchored under full-height lyrics
                                on phones (#3002)
    audio_lyrics_panel.dart     hosts MusicLyricsView over the
                                LyricsController, at the player's position
                                (#4767); for a track with no lyrics, hosts
                                LyricsLookupPanel over the
                                LyricsLookupController when the household
                                allows looking lyrics up online
    lyrics_editor_dialog_host.dart
                                hosts MusicLyricsEditorDialog over the
                                LyricsController: saves or removes a track's
                                lyrics, asking before a removal (#5445)
    audio_trim_panel.dart       hosts TrimBar over the player's recording,
                                at its position, seeking it to the handle
                                dragged (#4930)
    play_queue_sheet.dart       hosts MusicQueueList in a bottom sheet over
                                PlayQueueController and
                                MusicQueueSheetController (#2983, #3000)
  file_type_search_bar.dart     the Docs, Sheets and Slides filter field, keyed
                                by its keyPrefix; a package candidate, it only
                                needs QuarkTokens
  host_dialog.dart              edits AppSettings hosts
  host_manager.dart             edits AppSettings hosts
  nearby_quarks.dart            hosts DiscoveredQuarkList around a
                                QuarkDiscoveryController browsing mDNS
  quark_connect_form.dart       calls the connection services
  search_section_header.dart    labels a group of docs/sheets search results,
                                shared by DocSheetBody
  text_controller_scope.dart    owns a dialog's TextEditingController, so it is
                                disposed with the dialog rather than when the
                                dialog's future completes (#2012)
  upload_drop_zone.dart         takes a desktop drop through desktop_drop, an
                                app dependency the package does not have
```

The photos page is decoupled (#1732): `PhotosController` makes its service
calls, and what is left under `photos/` is the page's own parts. They hold no
domain state and call no service, but they are app-side because they need
something the package does not have or are only ever used by that page:
`photo_thumbnail.dart` (photo_manager, and `ThumbnailCacheManager.image`
over its disk cache),
`photos_empty_state.dart`, `photos_search_bar.dart` (the strip the page opens
to search by file name, #2059),
the album dialogs and menu (`album_name_dialog.dart`,
`delete_album_dialog.dart`, `keep_album_dialog.dart`, `album_actions_menu.dart`,
`album_share_sheet_host.dart`), the dialogs that make
or edit a rule-based collection and convert one to an album (`collection_dialog.dart`, which browses the
Quark for a folder rule, and `convert_collection_dialog.dart`, #3570), the dialog that sets an album's
auto-add rule and shows its log (`auto_add_dialog.dart`, #3568), the menu and
confirmation for a photo in an album view (`album_item_menu.dart`,
`remove_from_album_dialog.dart`), the menu for a photo in the library
(`library_photo_menu.dart`), and
`album_picker_sheet.dart`, which hosts the package `AlbumPickerSheet` around an
injected loader. `photos_bar_bottom.dart` is the second bar row; on a phone its
title is the chip that opens the Library picker, and its Tools menu holds
Grid size, since the sidebar is not stacked above the grid there (#4149). `device_upload_picker.dart` likewise only holds the choice for
the package `UploadTargetPicker`. Selecting wears the package
`FileSelectionBar`, the same bar Files and the trash use.
`photos/export/` is the export dialog (#3501): `ExportPhotosController` in
`lib/controllers/` makes the calls, and the dialog's views are app-side because
they read that controller and `Errors`; its folder step wraps the package
`QuarkFolderPicker`. `photos/save_to_phone/` is the Save to phone and Restore
to this phone dialog (#4167), over `SaveToPhoneController`; it is app-side for
the same reason, and its progress row is the package `QuarkProgressRow`.
`photos/export/photo_export_sheet.dart` is the export of photos as new files
(#4209): it composes the package `PhotoExportForm` over `PhotoExportController`
and reuses the export dialog's folder picker.

Settings is split into sections (#2350, #5166, #5170), one widget each under `settings/`:
`settings_appearance_tab.dart` (theme, high contrast, left-handed mode, theme color),
`settings_device_tab.dart` (backend hosts, auto-refresh interval, phone backup, folder backup in the desktop apps, photo cache, demo mode, and This device remote access, #4152),
`settings_apps_tab.dart` (notifications, Calendar, Photos, Music, and cloud import/storage shortcuts),
`settings_account_tab.dart` and `settings_about_tab.dart`. `settings_network_tab.dart` and
`settings_updates_tab.dart` are now the content of Settings' Network and
Maintenance sections (#4152, #5166), which load their data in `system/`, with the Network
tab's `remote_access_card.dart` (which
maps the Quark's status onto the package `RemoteAccessPanel`),
`connection_service_card.dart` and `connection_service_switch_dialog.dart` (which
do the same for the package `ConnectionServicePanel` and
`ConnectionServiceDialog`, #5660),
`custom_domain_card.dart` (which maps `CustomDomainController` onto the package
`QuarkCustomDomainCard`, #1558),
`remote_access_setup_sheet.dart` (the package `RemoteAccessSetupView` moved
along by `RemoteAccessController`) and `connected_devices_card.dart`. Remote
access details for support (#3613) sit under each switch:
`quark_remote_access_diagnostics_card.dart` on the Network tab, over
`RemoteAccessDiagnosticsController`, and `this_phone_diagnostics_card.dart`
under This device, over `ConnectionController`. Both wrap the package
`RemoteAccessDiagnosticsPanel` and stay app-side because they read those
controllers, `AppSettings` and the clipboard. `remote_access_measure_card.dart`
sits below them under This device (#4469): it owns a `RemoteAccessMeasureController`,
maps it onto the package `RemoteAccessMeasurePanel`, and stays app-side for the
same clipboard and controller reasons. The page still loads everything and hands each
tab its values and callbacks; the tabs stay app-side because they take the
app's service models and host `HostManager`, `SessionsSection`,
`ConnectDeviceSection`, `HostnameSection`, `SshAccessSection`, `RestartQuarkSection` and
`ResetQuarkSection`.

## Adding a widget

If it is presentational — data in, callbacks out, no services and no
navigation — it belongs in `packages/quark_widgets`, not here. Follow the
"Adding a widget" steps in that package's README, and the **Widget package
rules** section of [`AGENTS.md`](../../AGENTS.md) for the contract.

If it genuinely needs a service, put it here and keep it thin: a package widget
for the visuals, wrapped by an app widget that supplies the data and handles
the callbacks. `layout/theme_toggle_button.dart` is the smallest example of
that shape.
