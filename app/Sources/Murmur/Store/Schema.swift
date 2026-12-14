/// 和 pipeline/murmur/store.py 的 SCHEMA 逐字一致（空白除外），DatabaseTests.schemaMatchesPipeline 会比对。
enum Schema {
    static let sql = """
    create table if not exists recordings (
      id text primary key, started_at text not null, ended_at text, duration real,
      audio_path text not null, title text,
      status text not null,
      progress text, error text, pipeline_version integer, updated_at text not null);
    create table if not exists speakers (
      recording_id text not null, label text not null, seconds real not null, segments integer not null,
      vector text, name text, scores text,
      primary key (recording_id, label));
    create table if not exists utterances (
      id text primary key,
      recording_id text not null, start real not null, "end" real not null, at text not null,
      speaker_label text not null, name text, text text not null, updated_at text not null);
    create index if not exists utterances_by_rec on utterances(recording_id, start);
    create index if not exists utterances_by_update on utterances(updated_at);
    create table if not exists people (name text primary key, is_me integer not null default 0);
    create table if not exists voice_examples (
      id integer primary key, person text not null references people(name) on delete cascade,
      vector text not null, recording_id text, label text, added_at text not null);
    create table if not exists meta (key text primary key, value text);
    """
}
