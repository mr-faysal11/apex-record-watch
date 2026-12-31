# Record Watch 0.9.0

Oracle APEX dynamic action plug-in that shows who else has the same record open, and warns when someone saves or deletes it while you are still working.

Requires APEX 24.1 or later and Oracle Database 19c or later.

![Record Watch telling a user that someone else deleted the record](preview.png)

**[Try the demo](https://oracleapex.com/ords/r/workfortest/record-watch-demo/login)**: sign in with any made-up name, no password. Use a private window for the second user.

## Status: beta

Tested on APEX 26.2.2 with Oracle Database 23.26:

- two different users: open, editing, saved and deleted messages
- one user in two tabs, loading the new version, and refreshing the page
- the saved message stays after the session ends

Tested only with automated script tests, not in APEX: the pause for inactive users, and checking again when a tab is shown.

Also run on APEX 24.1.6 by the author. The detailed checks above were recorded on 26.2.2 only.

Not tested yet: APEX 24.2 to 26.1, and modal dialog pages. The import file uses the 24.1 format.

## Install

1. Run `record_watch_install.sql` in the application's parsing schema. It creates tables `RECORD_WATCH_PRESENCE` and `RECORD_WATCH_SAVES` and package `RECORD_WATCH`.
2. In App Builder, open Shared Components > Plug-ins > Import and import `dynamic_action_plugin_com_faisalmehmood_record_watch.sql`.

## Add it to a form page

1. Create a dynamic action with the event **Page Load** and the true action **Record Watch [Plug-In]**. Turn on **Fire on Initialization** if your APEX version shows that setting.
2. Set **Record Key Item(s)** to the primary key item, for example `P10_ID`.
3. Add a page process of type Execute Code, placed **after** the form's DML process:

   ```sql
   record_watch.record_saved(
       p_record_key => :P10_ID,
       p_deleted    => :REQUEST = 'DELETE' );
   ```

If you set a Record Type, pass the same text as `p_record_type`.

## Settings

| Setting | Default | Meaning |
|---|---|---|
| Record Key Item(s) | required | Nothing is shown while it is empty (a new record). |
| Record Type | empty | Pages with the same text watch the same records. Empty means this page only. |
| Check Interval | 15 seconds | Minimum 5. Each open form makes one small request per interval. |
| Pause After | 10 minutes | Checks stop when the user is inactive this long. |
| Display Name Item | empty | Item holding the name to show. Empty means the APEX user name. |

The page triggers `recordwatchchange` on `document` when the message changes, so you can react to it in your own JavaScript.

## Good to know

- **It warns, it does not lock.** Two people can still save. Keep **Prevent Lost Updates** on in the form process.
- **Session timeout:** checks keep the APEX session alive, so a session can last up to the Pause After time longer than its idle limit.
- **Leaving a page:** a user who closes the page disappears after 90 seconds, or three check intervals if that is longer.
- **Privacy:** anyone who can open a record sees the names of others who have it open. The record key is read from session state on the server, so users cannot ask about other records from the browser.
- **Background tabs:** browsers may slow checks to about once a minute. The page checks again as soon as the tab is shown.
- Public (not signed in) pages show nothing.

## Uninstall

Remove the dynamic actions and page processes, delete the plug-in, then run:

```sql
drop package record_watch;
drop table record_watch_presence purge;
drop table record_watch_saves purge;
```

## License

MIT. See [LICENSE](LICENSE).
