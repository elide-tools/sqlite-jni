/*
 * Copyright (c) 2026 Elide Technologies, Inc.
 * SPDX-License-Identifier: MIT
 *
 * smoke OPTIONS_FILE DB_PATH
 *
 * Fails unless the linked SQLite reports every compile option listed in OPTIONS_FILE (one per line,
 * as sqlite3_compileoption_get prints it; a leading '!' means the option must be absent), then
 * opens DB_PATH and exercises FTS5, JSON, R-Tree and ALTER TABLE ... DROP CONSTRAINT.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sqlite3.h"

static int failures = 0;

static void fail(const char *what, const char *detail) {
  fprintf(stderr, "FAIL: %s%s%s\n", what, detail ? ": " : "", detail ? detail : "");
  failures++;
}

static int check_options(const char *path) {
  char line[256];
  FILE *f = fopen(path, "r");
  if (!f) {
    perror(path);
    return 1;
  }
  for (int i = 0; sqlite3_compileoption_get(i); i++) printf("compile option: %s\n", sqlite3_compileoption_get(i));
  while (fgets(line, sizeof line, f)) {
    line[strcspn(line, "\r\n")] = 0;
    if (!line[0] || line[0] == '#') continue;
    int absent = line[0] == '!';
    const char *opt = line + absent;
    if (sqlite3_compileoption_used(opt) == absent) fail(absent ? "unexpected compile option" : "missing compile option", opt);
  }
  fclose(f);
  return 0;
}

static void exec(sqlite3 *db, const char *sql) {
  char *err = NULL;
  if (sqlite3_exec(db, sql, NULL, NULL, &err) != SQLITE_OK) {
    fail(sql, err);
    sqlite3_free(err);
  }
}

static void expect(sqlite3 *db, const char *sql, const char *want) {
  sqlite3_stmt *stmt = NULL;
  if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
    fail(sql, sqlite3_errmsg(db));
    return;
  }
  if (sqlite3_step(stmt) != SQLITE_ROW) {
    fail(sql, "no row");
  } else {
    const char *got = (const char *)sqlite3_column_text(stmt, 0);
    if (!got || strcmp(got, want) != 0) {
      char detail[512];
      snprintf(detail, sizeof detail, "got '%s', want '%s'", got ? got : "(null)", want);
      fail(sql, detail);
    }
  }
  sqlite3_finalize(stmt);
}

int main(int argc, char **argv) {
  if (argc != 3) {
    fprintf(stderr, "usage: %s OPTIONS_FILE DB_PATH\n", argv[0]);
    return 2;
  }
  printf("SQLite %s (%s)\n", sqlite3_libversion(), sqlite3_sourceid());
  if (check_options(argv[1])) return 1;

  remove(argv[2]);
  sqlite3 *db = NULL;
  if (sqlite3_open(argv[2], &db) != SQLITE_OK) {
    fail("open", sqlite3_errmsg(db));
    return 1;
  }

  exec(db, "CREATE VIRTUAL TABLE docs USING fts5(body);"
           "INSERT INTO docs(body) VALUES ('the quick brown fox'), ('lazy dogs sleep');");
  expect(db, "SELECT body FROM docs WHERE docs MATCH 'quick AND fox'", "the quick brown fox");

  expect(db, "SELECT json_extract('{\"a\":[1,{\"b\":\"ok\"}]}', '$.a[1].b')", "ok");
  expect(db, "SELECT json_group_array(value) FROM json_each('[3,1,2]')", "[3,1,2]");

  exec(db, "CREATE VIRTUAL TABLE boxes USING rtree(id, minx, maxx, miny, maxy);"
           "INSERT INTO boxes VALUES (1, 0, 10, 0, 10), (2, 20, 30, 20, 30);");
  expect(db, "SELECT group_concat(id) FROM boxes WHERE maxx >= 5 AND minx <= 25", "1,2");
  expect(db, "SELECT id FROM boxes WHERE minx >= 15", "2");

  exec(db, "CREATE TABLE t(a INTEGER, CONSTRAINT positive CHECK (a > 0));"
           "ALTER TABLE t DROP CONSTRAINT positive;"
           "INSERT INTO t VALUES (-1);");
  expect(db, "SELECT count(*) FROM t WHERE a = -1", "1");

  sqlite3_close(db);
  remove(argv[2]);
  if (failures) {
    fprintf(stderr, "%d check(s) failed\n", failures);
    return 1;
  }
  printf("smoke: ok\n");
  return 0;
}
