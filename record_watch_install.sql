-- Record Watch 0.9.0 - database objects
-- Run in the parsing schema of the APEX application (Oracle Database 19c+, APEX 24.1+).
set define off

create table record_watch_presence (
    tab_id        varchar2(32 char)              not null,
    app_id        number                         not null,
    record_type   varchar2(100 char)             not null,
    record_key    varchar2(400 char)             not null,
    app_user      varchar2(255 char)             not null,
    display_name  varchar2(255 char)             not null,
    is_editing    varchar2(1 char) default 'N'   not null,
    opened_on     timestamp with local time zone default systimestamp not null,
    last_seen     timestamp with local time zone default systimestamp not null,
    constraint record_watch_presence_pk primary key (tab_id),
    constraint record_watch_presence_ck check (is_editing in ('Y','N'))
)
/
create index record_watch_presence_ix1 on record_watch_presence (app_id, record_type, record_key)
/
create index record_watch_presence_ix2 on record_watch_presence (last_seen)
/
create table record_watch_saves (
    app_id        number                         not null,
    record_type   varchar2(100 char)             not null,
    record_key    varchar2(400 char)             not null,
    app_user      varchar2(255 char)             not null,
    display_name  varchar2(255 char)             not null,
    is_deleted    varchar2(1 char) default 'N'   not null,
    saved_on      timestamp with local time zone default systimestamp not null,
    constraint record_watch_saves_pk primary key (app_id, record_type, record_key),
    constraint record_watch_saves_ck check (is_deleted in ('Y','N'))
)
/
create index record_watch_saves_ix on record_watch_saves (saved_on)
/

create or replace package record_watch authid definer as

    -- Plug-in callbacks
    function render (
        p_dynamic_action in apex_plugin.t_dynamic_action,
        p_plugin         in apex_plugin.t_plugin )
        return apex_plugin.t_dynamic_action_render_result;

    function ajax (
        p_dynamic_action in apex_plugin.t_dynamic_action,
        p_plugin         in apex_plugin.t_plugin )
        return apex_plugin.t_dynamic_action_ajax_result;

    -- Call from a page process placed AFTER the form's DML process, so that it
    -- only runs when the save worked. Other users with the record open are told.
    -- p_record_key   : value of the Record Key Item (several: joined with a colon)
    -- p_record_type  : same text as the Record Type setting; empty = this page
    -- p_display_name : name shown to others; empty = the APEX user name
    procedure record_saved (
        p_record_key   in varchar2,
        p_record_type  in varchar2 default null,
        p_deleted      in boolean  default false,
        p_display_name in varchar2 default null );

    -- Deletes old rows. Also runs by itself when a watched page is opened.
    procedure purge;

end record_watch;
/

create or replace package body record_watch as

    function type_or_page ( p_type in varchar2 ) return varchar2 is
    begin
        return nvl(trim(p_type), 'PAGE_' || apex_application.g_flow_step_id);
    end type_or_page;

    function check_seconds ( p_dynamic_action in apex_plugin.t_dynamic_action ) return number is
    begin
        return greatest(5, nvl(to_number(p_dynamic_action.attribute_03), 15));
    end check_seconds;

    function utc ( p_time in timestamp with local time zone ) return varchar2 is
    begin
        return to_char(sys_extract_utc(p_time), 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
    end utc;

    -- Values come from session state, never from the browser, so a user cannot
    -- ask who has some other record open.
    function key_from_items ( p_items in varchar2 ) return varchar2 is
        l_items apex_t_varchar2 := apex_string.split(p_items, ',');
        l_key   varchar2(32767);
    begin
        for i in 1 .. l_items.count loop
            l_key := l_key || case when i > 1 then ':' end || v(upper(trim(l_items(i))));
        end loop;
        if replace(l_key, ':') is null then
            return null;                -- new record: nobody else can have it open
        end if;
        if length(l_key) > 400 then
            raise_application_error(-20001, 'Record Watch: record key is longer than 400 characters.');
        end if;
        return l_key;
    end key_from_items;

    procedure purge is
    begin
        delete from record_watch_presence where last_seen < systimestamp - interval '1' day;
        delete from record_watch_saves    where saved_on  < systimestamp - interval '2' day;
    end purge;

    procedure record_saved (
        p_record_key   in varchar2,
        p_record_type  in varchar2 default null,
        p_deleted      in boolean  default false,
        p_display_name in varchar2 default null )
    is
        l_app_id  number              := apex_application.g_flow_id;
        l_type    varchar2(100 char)  := type_or_page(p_record_type);
        l_user    varchar2(255)       := apex_application.g_user;
        l_name    varchar2(255 char)  := substr(nvl(p_display_name, apex_application.g_user), 1, 255);
        l_deleted varchar2(1)         := case when p_deleted then 'Y' else 'N' end;

        function update_row return boolean is
        begin
            update record_watch_saves
               set app_user = l_user, display_name = l_name,
                   is_deleted = l_deleted, saved_on = systimestamp
             where app_id = l_app_id and record_type = l_type and record_key = p_record_key;
            return sql%rowcount > 0;
        end update_row;
    begin
        if replace(p_record_key, ':') is null then
            return;
        end if;
        if not update_row then
            begin
                insert into record_watch_saves
                    ( app_id, record_type, record_key, app_user, display_name, is_deleted )
                values
                    ( l_app_id, l_type, p_record_key, l_user, l_name, l_deleted );
            exception
                when dup_val_on_index then
                    if not update_row then raise; end if;
            end;
        end if;

        -- The user is done with this page. Any other tab of theirs that is still
        -- open reports again at its next check.
        update record_watch_presence
           set last_seen = systimestamp - interval '1' hour
         where app_id = l_app_id and record_type = l_type
           and record_key = p_record_key and app_user = l_user;
    end record_saved;

    function render (
        p_dynamic_action in apex_plugin.t_dynamic_action,
        p_plugin         in apex_plugin.t_plugin )
        return apex_plugin.t_dynamic_action_render_result
    is
        l_result apex_plugin.t_dynamic_action_render_result;
        l_tab_id varchar2(32) := rawtohex(sys_guid());
        l_app_id number       := apex_application.g_flow_id;
        l_user   varchar2(255) := apex_application.g_user;
        l_type   varchar2(100 char);
        l_key    varchar2(400 char);
        l_name   varchar2(255 char);
    begin
        l_result.javascript_function := 'function(){}';
        if apex_authentication.is_public_user then
            return l_result;            -- visitors share one user name
        end if;

        l_key := key_from_items(p_dynamic_action.attribute_01);
        if l_key is null then
            return l_result;
        end if;

        l_type := type_or_page(p_dynamic_action.attribute_02);
        if p_dynamic_action.attribute_05 is not null then
            l_name := substr(v(upper(trim(p_dynamic_action.attribute_05))), 1, 255);
        end if;
        l_name := nvl(l_name, l_user);

        purge;
        insert into record_watch_presence
            ( tab_id, app_id, record_type, record_key, app_user, display_name )
        values
            ( l_tab_id, l_app_id, l_type, l_key, l_user, l_name );

        l_result.javascript_function := 'function(){ window.recordWatch.init(this.action); }';
        l_result.ajax_identifier     := apex_plugin.get_ajax_identifier;
        l_result.attribute_01        := l_tab_id;
        l_result.attribute_03        := check_seconds(p_dynamic_action);
        l_result.attribute_04        := p_dynamic_action.attribute_04;   -- pause after, minutes
        return l_result;
    end render;

    function ajax (
        p_dynamic_action in apex_plugin.t_dynamic_action,
        p_plugin         in apex_plugin.t_plugin )
        return apex_plugin.t_dynamic_action_ajax_result
    is
        l_result  apex_plugin.t_dynamic_action_ajax_result;
        l_tab_id  varchar2(32)  := substr(apex_application.g_x01, 1, 32);
        l_old_tab varchar2(32)  := substr(apex_application.g_x04, 1, 32);
        l_editing varchar2(1)   := case when apex_application.g_x02 = 'Y' then 'Y' else 'N' end;
        l_user    varchar2(255) := apex_application.g_user;
        l_app_id  number        := apex_application.g_flow_id;
        -- Background tabs may only be allowed to check once a minute
        l_expiry  number        := greatest(90, 3 * check_seconds(p_dynamic_action));
        -- An inactive user is marked as already gone
        l_age     number        := case when apex_application.g_x03 = 'Y' then l_expiry + 1 else 0 end;
        l_me      record_watch_presence%rowtype;
    begin
        begin
            select * into l_me
              from record_watch_presence
             where tab_id = l_tab_id and app_user = l_user and app_id = l_app_id;
        exception
            when no_data_found then
                apex_json.open_object;
                apex_json.write('ok', true);
                apex_json.write('stop', true);
                apex_json.close_object;
                return l_result;
        end;

        update record_watch_presence
           set is_editing = l_editing,
               last_seen  = systimestamp - numtodsinterval(l_age, 'SECOND')
         where tab_id = l_tab_id;

        -- Same browser tab after a refresh: retire its previous page view
        if l_old_tab is not null and l_old_tab <> l_tab_id then
            update record_watch_presence
               set last_seen = systimestamp - interval '1' hour
             where tab_id = l_old_tab and app_user = l_user and app_id = l_app_id;
        end if;

        apex_json.open_object;
        apex_json.write('ok', true);
        apex_json.open_array('others');
        for r in ( select app_user, max(display_name) display_name, max(is_editing) is_editing
                     from record_watch_presence
                    where app_id      = l_app_id
                      and record_type = l_me.record_type
                      and record_key  = l_me.record_key
                      and tab_id     <> l_tab_id
                      and last_seen   > systimestamp - numtodsinterval(l_expiry, 'SECOND')
                    group by app_user
                    order by 3 desc, 2 )
        loop
            apex_json.open_object;
            apex_json.write('name', r.display_name);
            apex_json.write('editing', r.is_editing = 'Y');
            apex_json.write('self', r.app_user = l_user);
            apex_json.close_object;
        end loop;
        apex_json.close_array;

        for r in ( select *
                     from record_watch_saves
                    where app_id      = l_app_id
                      and record_type = l_me.record_type
                      and record_key  = l_me.record_key
                      and saved_on    > l_me.opened_on )
        loop
            apex_json.open_object('saved');
            apex_json.write('name', r.display_name);
            apex_json.write('self', r.app_user = l_user);
            apex_json.write('deleted', r.is_deleted = 'Y');
            apex_json.write('at', utc(r.saved_on));
            apex_json.close_object;
        end loop;
        apex_json.close_object;
        return l_result;
    end ajax;

end record_watch;
/
show errors package record_watch
show errors package body record_watch
