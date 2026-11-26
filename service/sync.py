"""Account-scoped synchronization for the research app's SQLite journal."""
import base64
import binascii
import contextlib
import hashlib
import hmac
import json
import os
import sqlite3
import uuid
from pathlib import Path
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel, ConfigDict, Field, model_validator

router = APIRouter(prefix="/sync")
Kind = Literal["session", "plan", "exercise"]
Key = Annotated[str, Field(min_length=1, max_length=160)]
MAX_PAYLOAD = 8 * 1024 * 1024
PAGE_BYTES = 12 * 1024 * 1024
PAGE_ROWS = 32


def account_for(authorization: Annotated[str | None, Header()] = None):
    try:
        mapping = json.loads(os.environ["SYNC_ACCOUNTS_JSON"])
        if not isinstance(mapping, dict) or not mapping:
            raise ValueError()
        used = set(t.strip() for t in os.getenv("COACH_ACCESS_TOKENS", "").split(",") if t.strip())
        grants = []
        for account, tokens in mapping.items():
            normalized = str(uuid.UUID(account))
            if not isinstance(tokens, list) or not tokens:
                raise ValueError()
            for token in tokens:
                if not isinstance(token, str) or not token or token in used or token != token.strip():
                    raise ValueError()
                used.add(token)
                grants.append((normalized, token))
    except (KeyError, ValueError, TypeError):
        raise HTTPException(503, "账户同步尚未配置") from None
    if authorization and authorization.startswith("Bearer "):
        presented = authorization[7:].encode()
        for account, token in grants:
            if hmac.compare_digest(presented, token.encode()):
                return account
    raise HTTPException(401, "账户同步令牌无效")


class Wire(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Event(Wire):
    eventID: Key
    entityType: Kind
    entityID: Key
    baseRevision: int = Field(ge=0, le=2**63 - 1)
    payload: str | None = Field(default=None, max_length=(MAX_PAYLOAD + 2) // 3 * 4)

    def decoded(self):
        if self.payload is None:
            return None
        try:
            raw = base64.b64decode(self.payload, validate=True)
            if not raw or len(raw) > MAX_PAYLOAD:
                raise ValueError()
        except (binascii.Error, ValueError):
            raise HTTPException(422, "日志条目编码无效或超出大小限制") from None
        return raw


class Exchange(Wire):
    accountID: Key
    cursor: int = Field(ge=0, le=2**63 - 1)
    events: list[Event] = Field(max_length=16)

    @model_validator(mode="after")
    def unique_events(self):
        if len({e.eventID for e in self.events}) != len(self.events):
            raise ValueError("重复操作编号")
        if len({(e.entityType, e.entityID) for e in self.events}) != len(self.events):
            raise ValueError("每次交换只接受每个实体的一项更新")
        return self


def database():
    path = os.getenv("SYNC_DATABASE_PATH", "")
    if not path:
        raise HTTPException(503, "同步数据库尚未配置")
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(path, timeout=10, isolation_level=None)
    try:
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA synchronous=FULL")
        db.executescript("""
            CREATE TABLE IF NOT EXISTS sync_heads(
                owner TEXT NOT NULL, kind TEXT NOT NULL, id TEXT NOT NULL,
                revision INTEGER NOT NULL, seq INTEGER NOT NULL, payload BLOB,
                PRIMARY KEY(owner,kind,id), UNIQUE(owner,seq)
            );
            CREATE TABLE IF NOT EXISTS sync_receipts(
                owner TEXT NOT NULL, event TEXT NOT NULL, digest BLOB NOT NULL,
                revision INTEGER, seq INTEGER, PRIMARY KEY(owner,event)
            );
            """)
        return db
    except Exception:
        db.close()
        raise


def record(row):
    payload = row["payload"]
    return {"entityType": row["kind"], "entityID": row["id"], "revision": row["revision"],
            "sequence": row["seq"], "payload": base64.b64encode(payload).decode() if payload is not None else None}


def exchange(db, owner: str, request: Exchange):
    ack, conflicts = [], []
    head = db.execute("SELECT COALESCE(MAX(seq),0) FROM sync_heads WHERE owner=?", (owner,)).fetchone()[0]
    if request.cursor > head:
        raise HTTPException(409, "服务端日志版本早于设备，请检查同步服务和备份")
    for event in request.events:
        raw = event.decoded()
        digest = hashlib.sha256(event.model_dump_json().encode()).digest()
        key = (owner, event.entityType, event.entityID)
        previous = db.execute("SELECT * FROM sync_heads WHERE owner=? AND kind=? AND id=?", key).fetchone()
        receipt = db.execute("SELECT * FROM sync_receipts WHERE owner=? AND event=?", (owner, event.eventID)).fetchone()
        if receipt and not hmac.compare_digest(receipt["digest"], digest):
            raise HTTPException(409, "操作编号已用于不同内容")
        if receipt and receipt["revision"] is not None:
            revision, sequence = receipt["revision"], receipt["seq"]
        elif receipt is not None or event.baseRevision != (previous["revision"] if previous else 0):
            if previous is None:
                raise HTTPException(409, "源记录在服务端不存在，请检查同步服务和备份")
            if receipt is None:
                db.execute("INSERT INTO sync_receipts VALUES(?,?,?,NULL,NULL)", (owner, event.eventID, digest))
            conflicts.append({"eventID": event.eventID, "remote": record(previous)})
            continue
        else:
            revision = event.baseRevision + 1
            head += 1
            sequence = head
            db.execute("""INSERT INTO sync_heads VALUES(?,?,?,?,?,?) ON CONFLICT(owner,kind,id)
                          DO UPDATE SET revision=excluded.revision,seq=excluded.seq,payload=excluded.payload""",
                       (*key, revision, sequence, raw))
            db.execute("INSERT INTO sync_receipts VALUES(?,?,?,?,?)", (owner, event.eventID, digest, revision, sequence))
        ack.append({"eventID":event.eventID, "entityType":event.entityType, "entityID":event.entityID,
                    "revision":revision, "sequence":sequence})

    rows = db.execute("SELECT * FROM sync_heads WHERE owner=? AND seq>? ORDER BY seq LIMIT ?",
                      (owner, request.cursor, PAGE_ROWS + 1))
    changes, size, more = [], 0, False
    for row in rows:
        byte_count = len(row["payload"] or b"")
        if len(changes) >= PAGE_ROWS or (changes and size + byte_count > PAGE_BYTES):
            more = True
            break
        changes.append(record(row))
        size += byte_count
    cursor = changes[-1]["sequence"] if changes else request.cursor
    return {"accountID":owner, "ack":ack, "conflicts":conflicts, "changes":changes, "cursor":cursor, "hasMore":more}


@router.get("/info")
def info(owner: str = Depends(account_for)):
    if not os.getenv("SYNC_DATABASE_PATH", "").strip():
        raise HTTPException(503, "同步数据库尚未配置")
    return {"accountID": owner}


@router.post("/exchange")
def transact(request: Exchange, owner: str = Depends(account_for)):
    if request.accountID != owner:
        raise HTTPException(403, "令牌与本机绑定账户不匹配")
    try:
        with contextlib.closing(database()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            return exchange(db, owner, request)
    except (sqlite3.Error, OSError):
        raise HTTPException(503, "同步存储暂不可用，设备上的更改已保留") from None
