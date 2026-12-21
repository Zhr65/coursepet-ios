# MARK: - FastAPI 入口与路由
# V2 相对 V1 的架构故事：
#   V1：Agent 在 iOS 端跑，Key 存 Keychain，数据存本地 JSON —— 单设备、Key 在用户手里
#   V2：Agent 在服务器跑，Key 服务端持有，数据进 PostgreSQL —— 多端同步、多用户、可扩展
# 路由分三组：
#   /auth   注册登录（JWT）
#   /agent  对话（ReAct 循环，本项目的核心移植）
#   /sync   iOS 端数据上报（课表/步数/位置）
import hashlib
import json
import os
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

from fastapi import Depends, FastAPI, File, HTTPException, Query, UploadFile
from fastapi.responses import StreamingResponse
from sqlalchemy import delete, func, select, text
from sqlalchemy.orm import Session

from .agent.doc_parser import MAX_CHARS, MAX_CHUNKS, chunk_text, extract_text_ex
from .agent.embeddings import embed
from .agent.engine import _cheap_llm, generate_discover, reset_history, send as agent_send, stream as agent_stream
from .agent.eval import run_eval_suite
from .agent.scheduler import start_scheduler
from .agent.tools import (
    _next_class, _pending_homeworks, _today_schedule, _weather, perform_undo,
)
from .agent.week import current_week_number
from .assignments import apply_sync_result, qr_start, qr_status, run_sync, status_for
from .config import settings
from .database import Base, engine, get_db
from .invites import consume_invite, new_invite_code
from .ratelimit import check_rate_limit
from .textbook_price import compare_book_prices
from .models import AgentTask, AgentTaskResult, Course, CourseDoc, DailyBrief, DailyDiscover, EvalRun, InviteCode, LedgerEntry, MemoryEntry, Parcel, PetTask, PetTaskResult, PlatformAccount, ProactiveBrief, SyncedAssignment, User
from .agent.memory_crypto import decrypt_memory, encrypt_memory
from .notifications import push_bark
from .schemas import (
    AgentTaskOut, AppleLoginIn, AssignmentsOut, AccountStatusOut, AssignmentOut, AssignmentPushIn, ChatIn, ChatOut, CourseIn, CoursesSyncIn, DailyBriefOut, DDLAdviceIn,
    DiscoverFeedbackIn, DisplayMessage, DocsIn, InviteCreateIn, LocationIn, LoginIn, MemoryAddIn, MemoryPatchIn, ParcelsSyncIn, ParcelsSyncOut,
    LedgerEntryIn, PlatformAccountIn, PushKeyIn, RefreshIn, RegisterIn, SoulIn, StepsIn, TaskReadIn, TaskResultOut, TasksOut, TokenOut, WeeklyBriefIn,
)
from .security import (
    create_refresh_token, create_token, decrypt_platform_password,
    encrypt_platform_password, get_current_user, hash_password,
    verify_apple_identity_token, verify_password,
)

app = FastAPI(title="CoursePet API", version="2.0")


@app.on_event("startup")
def on_startup() -> None:
    """建表 + 轻量列迁移（开发期用 create_all；正式环境应换成 Alembic 迁移）"""
    Base.metadata.create_all(bind=engine)
    # parcels 加列（老库升级；PG 11+ 支持 ADD COLUMN IF NOT EXISTS，幂等）
    with engine.begin() as conn:
        conn.execute(text(
            "ALTER TABLE parcels ADD COLUMN IF NOT EXISTS tracking_no VARCHAR(32)"
        ))
        # course_docs 文件级课件列（RAG 课件知识库）
        conn.execute(text(
            "ALTER TABLE course_docs ADD COLUMN IF NOT EXISTS source_file VARCHAR(200)"
        ))
        conn.execute(text(
            "ALTER TABLE course_docs ADD COLUMN IF NOT EXISTS chunk_index INTEGER"
        ))
        # users 加 Bark 推送 Key 列（服务器主动推送；DEFAULT '' 让老行不为 NULL）
        conn.execute(text(
            "ALTER TABLE users ADD COLUMN IF NOT EXISTS bark_key VARCHAR(100) DEFAULT ''"
        ))
        # users 加第三方登录字段（Sign in with Apple / 微信）
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS apple_sub VARCHAR(128) NULL UNIQUE"))
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS apple_email VARCHAR(200) NULL"))
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS wechat_openid VARCHAR(128) NULL UNIQUE"))
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS login_method VARCHAR(16) DEFAULT 'password'"))
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS refresh_token VARCHAR(200) NULL"))
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS refresh_expire_at TIMESTAMP NULL"))
        # 管理员标记：默认 false，env ADMIN_USERNAME 配置的账号在启动时种入后置 true
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS is_admin BOOLEAN DEFAULT FALSE"))
        # 最近一段对话的一句话摘要（记忆提炼时顺带写）：注入 system prompt 让跨会话有连续感。
        # 不放进 memory_entries 是因为摘要不是"关于主人的事实"，混进去会污染召回。
        conn.execute(text("ALTER TABLE users ADD COLUMN IF NOT EXISTS last_summary VARCHAR(120) DEFAULT ''"))
        # 记忆命中时间：衰减层的时间基准（不是创建时间）。
        # 一条半年没提但每次都被召回的偏好，不该因为"记得早"被判成过时。
        conn.execute(text("ALTER TABLE memory_entries ADD COLUMN IF NOT EXISTS last_hit_at TIMESTAMP NULL"))
        # 课程起止周：教务课表逐门课自带。之前只有 week_parity，
        # 17-18 周的实践课在 1-16 周也被算作有效 → Agent 报"今天有课"但实际没课。
        conn.execute(text("ALTER TABLE courses ADD COLUMN IF NOT EXISTS start_week INTEGER DEFAULT 1"))
        conn.execute(text("ALTER TABLE courses ADD COLUMN IF NOT EXISTS end_week INTEGER DEFAULT 20"))

    # 首次启动种管理员：env 给的 ADMIN_USERNAME 不存在则创建（临时密码写日志），
    # 已存在则把 is_admin 置 true（保证 env 是单一事实源；不处理 → 改 env 没用）
    if settings.admin_username:
        from .database import SessionLocal
        from .security import hash_password
        import secrets as _secrets
        with SessionLocal() as db:
            admin = db.scalar(select(User).where(User.username == settings.admin_username))
            if admin is None:
                temp_pwd = _secrets.token_urlsafe(12)
                admin = User(
                    username=settings.admin_username,
                    password_hash=hash_password(temp_pwd),
                    pet_name="管理员",
                    is_admin=True,
                    login_method="password",
                )
                db.add(admin)
                db.commit()
                # 显式高亮，便于部署时一眼看到
                print("=" * 60, flush=True)
                print(f"[ADMIN SEED] 已创建管理员: {settings.admin_username}", flush=True)
                print(f"[ADMIN SEED] 临时密码: {temp_pwd}", flush=True)
                print(f"[ADMIN SEED] 首次登录后请立即在 App 里改密码", flush=True)
                print("=" * 60, flush=True)
            elif not admin.is_admin:
                admin.is_admin = True
                db.commit()

    # 异步任务调度循环（Muse 式后台执行）——建表完成后再启动扫描
    start_scheduler()


# ── 健康检查（Appetize/穿透后的第一验证点）────────────
@app.get("/health")
def health() -> dict:
    return {"status": "ok", "service": "coursepet-api", "version": "2.0"}


# ── 认证 ──────────────────────────────────────────────
def _issue_tokens(user: User, db: Session) -> TokenOut:
    """统一签发 access_token + refresh_token 并落库"""
    rt, rt_expire = create_refresh_token()
    user.refresh_token = rt
    user.refresh_expire_at = rt_expire
    db.commit()
    return TokenOut(
        access_token=create_token(user.id),
        refresh_token=rt,
        pet_name=user.pet_name,
        login_method=user.login_method or "password",
        is_admin=bool(user.is_admin),
        # 端侧按 user_id 分数据集（本地目录/键前缀）；username 只用于界面展示，
        # 不用它做隔离键——用户名可改、也可能恰好和别人重名（虽然唯一约束挡了）
        user_id=user.id,
        username=user.username,
    )


# ── 邀请码（软注册门槛：码存库，随时增删，不用重启）────────
def _invite_out(row: InviteCode) -> dict:
    return {
        "id": row.id, "code": row.code, "note": row.note,
        "max_uses": row.max_uses, "used_count": row.used_count,
        "expires_at": row.expires_at.isoformat() if row.expires_at else None,
        "disabled": row.disabled,
    }


@app.post("/auth/invite")
def create_invite(body: InviteCreateIn,
                  user: User = Depends(get_current_user),
                  db: Session = Depends(get_db)) -> dict:
    """生成邀请码（需管理员）。默认 1 人 1 码、7 天有效。"""
    if not user.is_admin:
        raise HTTPException(status_code=403, detail="需要管理员权限")
    for _ in range(6):
        code = new_invite_code()
        if db.scalar(select(InviteCode).where(InviteCode.code == code)) is None:
            break
    else:
        raise HTTPException(status_code=500, detail="邀请码生成冲突，请重试")
    row = InviteCode(
        code=code, created_by=user.id, note=body.note,
        max_uses=body.max_uses,
        expires_at=(datetime.utcnow() + timedelta(days=body.expires_days))
                   if body.expires_days > 0 else None,
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return _invite_out(row)


@app.get("/auth/invite")
def list_invites(user: User = Depends(get_current_user),
                 db: Session = Depends(get_db)) -> dict:
    """列出我生成的邀请码（需管理员）"""
    if not user.is_admin:
        raise HTTPException(status_code=403, detail="需要管理员权限")
    rows = db.scalars(
        select(InviteCode).where(InviteCode.created_by == user.id)
        .order_by(InviteCode.id.desc())
    ).all()
    return {"invites": [_invite_out(r) for r in rows]}


@app.delete("/auth/invite/{invite_id}")
def revoke_invite(invite_id: int,
                  user: User = Depends(get_current_user),
                  db: Session = Depends(get_db)) -> dict:
    """吊销邀请码（软删除：置 disabled，保留记录便于排查；需管理员）"""
    if not user.is_admin:
        raise HTTPException(status_code=403, detail="需要管理员权限")
    row = db.get(InviteCode, invite_id)
    if row is None or row.created_by != user.id:
        raise HTTPException(status_code=404, detail="邀请码不存在")
    row.disabled = True
    db.commit()
    return {"ok": True}


@app.post("/auth/register", response_model=TokenOut)
def register(body: RegisterIn, db: Session = Depends(get_db)) -> TokenOut:
    # 注册门槛二选一：REGISTER_OPEN=true → 全开放；否则必须凭有效邀请码
    exists = db.scalar(select(User).where(User.username == body.username))
    if exists:
        raise HTTPException(status_code=400, detail="用户名已被占用")
    if not settings.register_open and not consume_invite(db, body.invite):
        raise HTTPException(status_code=403, detail="需要有效邀请码（可向管理员索取）")
    user = User(username=body.username,
                password_hash=hash_password(body.password),
                pet_name=body.pet_name,
                login_method="password")
    db.add(user)
    db.commit()
    db.refresh(user)
    return _issue_tokens(user, db)


@app.post("/auth/login", response_model=TokenOut)
def login(body: LoginIn, db: Session = Depends(get_db)) -> TokenOut:
    user = db.scalar(select(User).where(User.username == body.username))
    if user is None or not verify_password(body.password, user.password_hash):
        raise HTTPException(status_code=401, detail="用户名或密码不对")
    return _issue_tokens(user, db)


@app.post("/auth/apple-login", response_model=TokenOut)
def apple_login(body: AppleLoginIn, db: Session = Depends(get_db)) -> TokenOut:
    """Sign in with Apple：用 identity_token 验证 → 首次自动注册 → 返回 JWT

    Apple 第一次授权时会给 full name，之后都是 nil；邮箱用户可选"隐藏"
    时会返回 relay 地址（xxx@privaterelay.appleid.com），但 sub 永远不变，
    所以我们只靠 sub 匹配用户。"""
    try:
        payload = verify_apple_identity_token(body.identity_token)
    except Exception:
        raise HTTPException(status_code=401, detail="Apple 登录验证失败")

    apple_sub = payload["sub"]
    apple_email = payload.get("email")

    # 已有绑定 → 直接发 token
    user = db.scalar(select(User).where(User.apple_sub == apple_sub))
    if user is not None:
        # 邮箱可能每次不同（用户改了 relay 设置），同步一下
        if apple_email and apple_email != user.apple_email:
            user.apple_email = apple_email
            db.commit()
        return _issue_tokens(user, db)

    # 新建用户：用户名用 apple_sub 的前 16 位（唯一但不暴露 sub 全量）
    display_name = (body.given_name or body.family_name or "同学")
    new_username = f"apple_{apple_sub[:12]}"
    pet_name = f"{display_name}的宠物"

    # 防止用户名撞（极低概率，撞了循环加后缀）
    suffix = 0
    while db.scalar(select(User).where(User.username == new_username)):
        new_username = f"apple_{apple_sub[:10]}{suffix}"
        suffix += 1

    user = User(
        username=new_username,
        password_hash=hash_password(os.urandom(16).hex()),   # 随机密码，用户永远不会用密码登录
        pet_name=pet_name,
        apple_sub=apple_sub,
        apple_email=apple_email,
        login_method="apple",
    )
    db.add(user)
    db.commit()
    db.refresh(user)
    return _issue_tokens(user, db)


@app.post("/auth/refresh", response_model=TokenOut)
def refresh(body: RefreshIn, db: Session = Depends(get_db)) -> TokenOut:
    """用 refresh_token 换新 access_token（一次登录的核心：30 天内无需再次认证）

    校验：refresh_token 在 users 表里存在 + 未过期；成功则重新签发并刷新过期时间（滑动续），
    这样只要用户每 30 天至少开一次 App，就永远不会被踢回登录页。"""
    from datetime import datetime as _dt
    user = db.scalar(select(User).where(User.refresh_token == body.refresh_token))
    if user is None:
        raise HTTPException(status_code=401, detail="refresh_token 无效")
    if user.refresh_expire_at is None or user.refresh_expire_at < _dt.utcnow():
        raise HTTPException(status_code=401, detail="refresh_token 已过期")
    return _issue_tokens(user, db)


@app.post("/auth/logout")
def logout(db: Session = Depends(get_db), user: User = Depends(get_current_user)) -> dict:
    """登出：清掉 refresh_token（AccessToken 自带过期，自然失效）"""
    user.refresh_token = None
    user.refresh_expire_at = None
    db.commit()
    return {"ok": True}


# ── Agent 对话 ────────────────────────────────────────
@app.post("/agent/chat", response_model=ChatOut)
async def chat(body: ChatIn, user: User = Depends(get_current_user)) -> ChatOut:
    """一次 ReAct 完整过程：user/tool_trace/assistant 消息序列"""
    check_rate_limit(user.id)
    messages = await agent_send(user, body.message, images=body.images,
                                calendar_context=body.calendar_context,
                                turns_since_extract=body.turns_since_extract)
    # engine 返回的是 dataclass，转成 Pydantic 模型（两者同名不同类）
    return ChatOut(messages=[DisplayMessage(kind=m.kind, text=m.text) for m in messages])


@app.post("/agent/chat/stream")
async def chat_stream(body: ChatIn, user: User = Depends(get_current_user)) -> StreamingResponse:
    """流式对话（NDJSON）：每产生一条展示消息立即推一行 JSON，最后一行 {"done": true}。

    过程标签先到、最终回答后到——客户端边收边渲染，多轮工具调用的等待
    不再是一整块空白。iOS 端 404 时自动回落非流式 /agent/chat。"""
    check_rate_limit(user.id)
    async def gen():
        async for m in agent_stream(user, body.message, images=body.images,
                                    calendar_context=body.calendar_context,
                                    turns_since_extract=body.turns_since_extract):
            yield json.dumps({"kind": m.kind, "text": m.text}, ensure_ascii=False) + "\n"
        yield json.dumps({"done": True}) + "\n"
    return StreamingResponse(gen(), media_type="application/x-ndjson")


@app.delete("/agent/history")
def clear_history(user: User = Depends(get_current_user)) -> dict:
    reset_history(user.id)
    return {"ok": True}


@app.post("/agent/soul")
def save_soul(body: SoulIn, user: User = Depends(get_current_user)) -> dict:
    """App 端推送 SOUL.md 人格说明书（Muse 式灵魂文件）。
    落到 {files_root}/{user_id}/SOUL.md，对话时由 prompts.load_soul 读取注入。"""
    from .agent.prompts import soul_file_path
    path = soul_file_path(user)
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body.content, encoding="utf-8")
    except OSError as e:
        raise HTTPException(status_code=500, detail=f"SOUL.md 写入失败：{e}")
    return {"ok": True}


@app.post("/agent/undo")
def undo(user: User = Depends(get_current_user),
         db: Session = Depends(get_db)) -> dict:
    """撤销最近一次 Agent 写入（交互原则 8）——与工具 undo_last_write 共用同一实现"""
    return {"undone": perform_undo(user, db)}


# ── 兴趣动态 + 记忆管理（Muse 式"越用越懂你"）─────────
@app.post("/agent/discover")
async def discover(user: User = Depends(get_current_user),
                   db: Session = Depends(get_db)) -> dict:
    """按用户记忆里的兴趣生成一条趣味分享。
    点赞/点踩经 /agent/discover/feedback 写回记忆表，形成反馈闭环。"""
    try:
        topic, title, body = await generate_discover(db, user)
    except ValueError as e:
        raise HTTPException(status_code=502, detail=str(e))
    return {"topic": topic, "title": title, "body": body}


@app.get("/agent/discover/today")
def discover_today(user: User = Depends(get_current_user),
                   db: Session = Depends(get_db)) -> dict:
    """今天的预生成动态（scheduler 每天 08:05 生成落表）。
    没有就返回 null——客户端回落到实时生成。打开即见，0 等待。"""
    today = datetime.now(ZoneInfo("Asia/Shanghai")).date()
    row = db.scalar(select(DailyDiscover).where(
        DailyDiscover.user_id == user.id, DailyDiscover.day == today))
    if row is None:
        return {"item": None}
    return {"item": {"topic": row.topic, "title": row.title, "body": row.body}}


@app.post("/agent/discover/feedback")
def discover_feedback(body: DiscoverFeedbackIn,
                      user: User = Depends(get_current_user),
                      db: Session = Depends(get_db)) -> dict:
    """动态板块的点赞/点踩 → 记忆表（下次生成自动多推/避开该话题）"""
    fact = (f"用户对「{body.topic}」内容感兴趣（点赞了相关分享）" if body.liked
            else f"用户对「{body.topic}」推送不感兴趣（点踩）")
    db.add(MemoryEntry(user_id=user.id, kind="preference",
                       content=encrypt_memory(user.id, fact)))
    db.commit()
    return {"ok": True}


@app.get("/agent/memory")
def list_memory(user: User = Depends(get_current_user),
                db: Session = Depends(get_db)) -> dict:
    """长期记忆可视化：本用户的全部活跃记忆（新→旧，解密返回），记忆管理页用"""
    rows = db.scalars(
        select(MemoryEntry)
        .where(MemoryEntry.user_id == user.id, MemoryEntry.superseded_by.is_(None))
        .order_by(MemoryEntry.id.desc())).all()
    items = []
    for m in rows:
        fact = decrypt_memory(user.id, m.content)
        if fact:
            items.append({"id": m.id, "fact": fact, "kind": m.kind,
                          "created_at": m.created_at.isoformat() if m.created_at else None})
    return {"items": items, "cap": 300}


@app.post("/agent/memory")
def add_memory(body: MemoryAddIn,
               user: User = Depends(get_current_user),
               db: Session = Depends(get_db)) -> dict:
    """管理页手动加一条记忆（默认 fact 类）"""
    db.add(MemoryEntry(user_id=user.id, kind="fact",
                       content=encrypt_memory(user.id, body.fact.strip())))
    db.commit()
    return {"ok": True}


@app.patch("/agent/memory/{memory_id}")
def edit_memory(memory_id: int, body: MemoryPatchIn,
                user: User = Depends(get_current_user),
                db: Session = Depends(get_db)) -> dict:
    """管理页编辑一条记忆：内容原地改（重新加密），kind 可选改"""
    m = db.get(MemoryEntry, memory_id)
    if m is None or m.user_id != user.id or m.superseded_by is not None:
        raise HTTPException(status_code=404, detail="记忆不存在")
    m.content = encrypt_memory(user.id, body.fact.strip())
    if body.kind:
        m.kind = body.kind
    db.commit()
    return {"ok": True}


@app.delete("/agent/memory/{memory_id}")
def delete_memory(memory_id: int, user: User = Depends(get_current_user),
                  db: Session = Depends(get_db)) -> dict:
    """删除单条记忆（user_id 强制隔离，别人的记忆删不动）"""
    m = db.get(MemoryEntry, memory_id)
    if m is not None and m.user_id == user.id:
        db.delete(m)
        db.commit()
    return {"ok": True}


@app.delete("/agent/memory")
def clear_memory(user: User = Depends(get_current_user),
                 db: Session = Depends(get_db)) -> dict:
    """清空本用户全部记忆"""
    db.execute(delete(MemoryEntry).where(MemoryEntry.user_id == user.id))
    db.commit()
    return {"ok": True}


# ── Agent 评测（模式 10：评估观测）──────────────────────
@app.post("/agent/eval")
async def run_eval(user: User = Depends(get_current_user)) -> dict:
    """跑全量评测集（31 条，约 3~5 分钟）：专用账号 + 固定 fixture + 工具/关键词/反调用三重断言。

    每条用例独立会话并记录延迟/token 明细；结果落 eval_runs 表形成分数时间曲线——
    改 prompt / 换模型前后各跑一次，掉分即回归。gate.passed=False 表示跌破门禁线。"""
    return await run_eval_suite(user)


@app.get("/agent/eval/history")
def eval_history(user: User = Depends(get_current_user),
                 db: Session = Depends(get_db)) -> list[dict]:
    """最近 10 次评测的分数曲线（不含明细，明细见 /agent/eval 返回）"""
    rows = db.scalars(
        select(EvalRun).order_by(EvalRun.id.desc()).limit(10)
    ).all()
    return [
        {
            "run_id": r.id,
            "model": r.model,
            "score": round(r.passed / r.total * 100, 1) if r.total else 0,
            "passed": r.passed,
            "total": r.total,
            "duration_ms": r.duration_ms,
            "at": r.created_at.isoformat(),
        }
        for r in rows
    ]


# ── 数据同步（iOS → 服务器）──────────────────────────
@app.post("/sync/courses")
def sync_courses(body: CoursesSyncIn, user: User = Depends(get_current_user),
                 db: Session = Depends(get_db)) -> dict:
    """整表替换式导入课表（与 iOS OCR 导入的"确认页提交"对齐）"""
    db.query(Course).filter(Course.user_id == user.id).delete()
    for c in body.courses:
        db.add(Course(user_id=user.id, **c.model_dump()))
    if body.semester_start_date:
        try:
            user.semester_start_date = date.fromisoformat(body.semester_start_date)
        except ValueError:
            raise HTTPException(status_code=400, detail="semester_start_date 格式应为 YYYY-MM-DD")
    db.commit()
    return {"ok": True, "imported": len(body.courses)}


@app.get("/sync/courses")
def get_courses(user: User = Depends(get_current_user),
                db: Session = Depends(get_db)) -> dict:
    rows = db.scalars(select(Course).where(Course.user_id == user.id)).all()
    return {
        "semester_start_date": user.semester_start_date.isoformat() if user.semester_start_date else None,
        "courses": [
            {"name": c.name, "teacher": c.teacher, "location": c.location,
             "day_of_week": c.day_of_week, "start_time": c.start_time,
             "end_time": c.end_time, "week_parity": c.week_parity,
             "start_week": c.start_week, "end_week": c.end_week}
            for c in rows
        ],
    }


# ── 记账（多端同步：iOS / 安卓共用后端账本）────────────
@app.get("/ledger")
def list_ledger(user: User = Depends(get_current_user),
                db: Session = Depends(get_db)) -> dict:
    """返回当前用户全部账目，按消费时间倒序（最新在前）。"""
    rows = db.scalars(
        select(LedgerEntry).where(LedgerEntry.user_id == user.id)
        .order_by(LedgerEntry.created_at.desc())
    ).all()
    return {
        "entries": [
            {"id": e.id, "amount": float(e.amount), "category": e.category,
             "note": e.note, "date": e.created_at.isoformat(), "source": None}
            for e in rows
        ],
    }


@app.post("/ledger")
def add_ledger(body: LedgerEntryIn, user: User = Depends(get_current_user),
               db: Session = Depends(get_db)) -> dict:
    """记一笔账。date 不传则服务端取当前时间。"""
    when = body.date or datetime.utcnow()
    e = LedgerEntry(user_id=user.id, amount=body.amount,
                    category=body.category, note=body.note,
                    created_at=when)
    db.add(e)
    db.commit()
    db.refresh(e)
    return {"id": e.id, "amount": float(e.amount), "category": e.category,
            "note": e.note, "date": e.created_at.isoformat()}


@app.delete("/ledger/{entry_id}")
def delete_ledger(entry_id: int, user: User = Depends(get_current_user),
                  db: Session = Depends(get_db)) -> dict:
    """删一笔账（仅限本人，防止越权删他人数据）。"""
    e = db.get(LedgerEntry, entry_id)
    if e is None or e.user_id != user.id:
        raise HTTPException(status_code=404, detail="账目不存在")
    db.delete(e)
    db.commit()
    return {"ok": True}


@app.post("/sync/steps")
def sync_steps(body: StepsIn, user: User = Depends(get_current_user)) -> dict:
    """步数上报：端侧采集（CoreMotion）→ 服务端聚合，Agent 工具查这里"""
    user.today_steps = body.steps
    user.steps_date = date.today()
    return {"ok": True}


@app.post("/sync/location")
def sync_location(body: LocationIn, user: User = Depends(get_current_user)) -> dict:
    """位置上报：天气工具需要经纬度调 Open-Meteo"""
    user.latitude = body.latitude
    user.longitude = body.longitude
    return {"ok": True}


# ── 推送通知（Bark 通道，服务器主动推送）──────────────
@app.get("/sync/push-key")
def get_push_key(user: User = Depends(get_current_user)) -> dict:
    """当前 Bark 推送 Key（设置页回显；空串=未开启推送）"""
    return {"bark_key": user.bark_key or ""}


@app.post("/sync/push-key")
async def save_push_key(body: PushKeyIn, user: User = Depends(get_current_user),
                        db: Session = Depends(get_db)) -> dict:
    """保存 Bark 推送 Key（空串=关闭推送）；非空立即发一条测试推送验证通路。

    Key 是 Bark App 首页复制的设备标识（形如长串字母数字），推送到用户手机
    走 Bark 自己的 APNs 证书——免签名/免费开发者账号也能真正"App 没开也收到"。
    容错：直接粘贴整条示例 URL（https://api.day.app/KEY/title/body?...）也能存，
    自动抠出真正的 Key。"""
    key = body.bark_key.strip()
    if "api.day.app/" in key:                       # 粘了完整 URL → 取 KEY 那一段
        key = key.split("api.day.app/", 1)[1]
    key = key.split("/", 1)[0].split("?", 1)[0]     # 甩掉尾随路径/查询参数
    user.bark_key = key.strip("`'\" ")[:100]        # 再甩掉手滑带上的引号反引号
    db.commit()
    if not user.bark_key:
        return {"ok": True, "test": None}
    test_ok = await push_bark(user.bark_key, "CoursePet 测试推送",
                              "通道打通啦～之后定时任务结果、作业截止提醒都会推到这里")
    return {"ok": True, "test": test_ok}


@app.post("/sync/docs")
def sync_docs(body: DocsIn, user: User = Depends(get_current_user),
              db: Session = Depends(get_db)) -> dict:
    """课程资料上传（模式 7 RAG 的数据入口，预留 iOS OCR 接入）：
    文本 → 本地哈希嵌入 → pgvector。检索走 Agent 工具 search_course_materials"""
    content = body.content.strip()[:4000]
    if not content:
        raise HTTPException(status_code=400, detail="内容不能为空")
    doc = CourseDoc(user_id=user.id, title=(body.title.strip() or "未命名资料")[:120],
                    content=content, vector=embed(content))
    db.add(doc)
    db.commit()
    return {"ok": True, "doc_id": doc.id}


# ── 课件知识库（文件级 RAG）：上传 → 抽文本 → 分块 → 每块一行入库 ──
_ALLOWED_DOC_EXT = {"pdf", "docx", "pptx", "txt", "md"}


@app.post("/sync/docs/file")
def upload_doc_file(file: UploadFile = File(...),
                    name: str = Query("", max_length=120),
                    user: User = Depends(get_current_user),
                    db: Session = Depends(get_db)) -> dict:
    """整份课件文件入库（multipart）：服务器抽文本 + 语义分块 + 逐块嵌入。

    中文显示名走 query 的 name（multipart header 按 RFC 只放 ASCII 文件名，
    否则 python-multipart 解码易乱码）。≤100MB；块数超上限会截断并在 truncated 标出。

    注意体积上限和"能进多少字"是两件事：同样 50MB，带图 PPT 可能只有 3 万字，
    纯文字教材是 60 万字。真正的天花板是 doc_parser.MAX_CHARS/MAX_CHUNKS。"""
    display_name = (name or file.filename or "未命名课件").strip()[:120]
    ext = display_name.rsplit(".", 1)[-1].lower() if "." in display_name else ""
    if ext not in _ALLOWED_DOC_EXT:
        raise HTTPException(status_code=400, detail=f"不支持的文件格式：.{ext or '未知'}")
    data = file.file.read()
    if len(data) > 100 * 1024 * 1024:
        raise HTTPException(status_code=400, detail="文件太大（上限 100MB）")
    if not data:
        raise HTTPException(status_code=400, detail="文件内容为空")

    try:
        text, chars_truncated = extract_text_ex(file.filename or display_name, data)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    # 只分块一遍再截断。原来是 chunk_text(text) + chunk_text(max_chunks=None) 跑两遍，
    # 20 万字课件等于白跑一次滑窗；顺带回总块数，UI 才能说清"只入库了前 N 段"
    all_chunks = chunk_text(text, max_chunks=None)
    chunks = all_chunks[:MAX_CHUNKS]
    total_chunks = len(all_chunks)
    truncated = total_chunks > len(chunks)

    # 同名文件重传 = 覆盖，不是追加。
    # 资料库按 source_file 聚合展示，同名两份会显示成"一个文件但块数翻倍"；
    # 更要紧的是检索按文件去重取最近块，重复内容会占住坑位，把别的资料挤出去。
    # 放在解析成功之后执行：解析失败（加密/扫描版）绝不能把已有资料删掉。
    db.query(CourseDoc).filter(CourseDoc.user_id == user.id,
                               CourseDoc.source_file == display_name) \
        .delete(synchronize_session=False)
    db.commit()

    # 分批入库：1200 块 × 256 维向量挤在一个事务里，commit 时要一次性刷全部 INSERT，
    # 期间还持有行锁；按 200 块一批，进程被系统杀掉最多丢最后一批，前面已经可用。
    _BATCH = 200
    for start in range(0, len(chunks), _BATCH):
        for i in range(start, min(start + _BATCH, len(chunks))):
            chunk = chunks[i]
            db.add(CourseDoc(user_id=user.id, title=f"{display_name}·第{i + 1}段"[:120],
                             content=chunk, vector=embed(chunk),
                             source_file=display_name, chunk_index=i))
        db.commit()
    return {"ok": True, "file": display_name, "chunks": len(chunks),
            "total_chunks": total_chunks, "max_chunks": MAX_CHUNKS,
            "truncated": truncated,
            "chars_truncated": chars_truncated,
            "max_chars": MAX_CHARS}


@app.get("/sync/docs/files")
def list_doc_files(user: User = Depends(get_current_user),
                   db: Session = Depends(get_db)) -> dict:
    """资料库列表：文件组分块聚合成一行（管理页按文件展示/删除），散条单独列出"""
    file_rows = db.execute(
        select(CourseDoc.source_file, func.count(), func.min(CourseDoc.created_at))
        .where(CourseDoc.user_id == user.id, CourseDoc.source_file.isnot(None))
        .group_by(CourseDoc.source_file)
        .order_by(func.min(CourseDoc.created_at).desc())
    ).all()
    loose_rows = db.scalars(
        select(CourseDoc).where(CourseDoc.user_id == user.id, CourseDoc.source_file.is_(None))
        .order_by(CourseDoc.created_at.desc())
    ).all()
    return {
        "files": [
            {"name": r[0], "chunks": r[1], "created_at": r[2].isoformat() if r[2] else None}
            for r in file_rows
        ],
        "loose": [
            {"id": d.id, "title": d.title, "created_at": d.created_at.isoformat() if d.created_at else None}
            for d in loose_rows
        ],
    }


@app.delete("/sync/docs/file")
def delete_doc_file(name: str = Query(..., max_length=120),
                    user: User = Depends(get_current_user),
                    db: Session = Depends(get_db)) -> dict:
    """删除一份文件课件及其全部分块（只删当前用户的行，越权删除不存在）"""
    deleted = db.query(CourseDoc).filter(
        CourseDoc.user_id == user.id, CourseDoc.source_file == name).delete()
    db.commit()
    if not deleted:
        raise HTTPException(status_code=404, detail="文件不存在")
    return {"ok": True, "deleted": deleted}


@app.delete("/sync/docs/{doc_id}")
def delete_loose_doc(doc_id: int, user: User = Depends(get_current_user),
                     db: Session = Depends(get_db)) -> dict:
    """删除一条散条资料（聊天里存的单条笔记）；不存在或非本人 → 404"""
    doc = db.get(CourseDoc, doc_id)
    if doc is None or doc.user_id != user.id:
        raise HTTPException(status_code=404, detail="资料不存在")
    db.delete(doc)
    db.commit()
    return {"ok": True}


@app.post("/sync/parcels", response_model=ParcelsSyncOut)
def sync_parcels(body: ParcelsSyncIn, user: User = Depends(get_current_user),
                 db: Session = Depends(get_db)) -> ParcelsSyncOut:
    """快递列表同步（数据同源原则）：手机端整表上推，服务器 Agent 记的快递合并保留。

    合并规则：服务器原有记录里，取件码+驿站 对不上手机列表的（=Agent 在聊天里
    记的、手机端还没有的），追加进结果一并返回——端侧把这条落库，双端收敛一致。"""
    phone_keys = {(p.code, p.station) for p in body.parcels}
    orphans = [o for o in db.scalars(select(Parcel).where(Parcel.user_id == user.id)).all()
               if (o.code, o.station) not in phone_keys]
    db.query(Parcel).filter(Parcel.user_id == user.id).delete()
    for p in body.parcels:
        db.add(Parcel(user_id=user.id, code=p.code, station=p.station or "未识别驿站",
                      note=p.note, tracking_no=p.tracking_number, is_picked=p.is_picked))
    merged = list(body.parcels) + [
        ParcelIn(code=o.code, station=o.station, note=o.note,
                 tracking_number=o.tracking_no, is_picked=o.is_picked)
        for o in orphans
    ]
    for o in orphans:
        db.add(Parcel(user_id=user.id, code=o.code, station=o.station,
                      note=o.note, tracking_no=o.tracking_no, is_picked=o.is_picked))
    db.commit()
    return ParcelsSyncOut(parcels=merged)


# ── 作业平台同步（学习通/智慧树 → 事务页作业）──────────
@app.post("/sync/platform-account")
def bind_platform_account(body: PlatformAccountIn,
                          user: User = Depends(get_current_user),
                          db: Session = Depends(get_db)) -> dict:
    """绑定作业平台账号：绑定即实时验证——真登录一次并试拉作业，
    账号密码错误/需要验证码当场报错，绝不把无效凭据存进库。"""
    items, complete, error = run_sync(body.platform, body.username, body.password)
    if error:
        raise HTTPException(status_code=400, detail=error)
    account = db.scalar(select(PlatformAccount).where(
        PlatformAccount.user_id == user.id,
        PlatformAccount.platform == body.platform))
    if account is None:
        account = PlatformAccount(user_id=user.id, platform=body.platform,
                                  username=body.username, password_enc="")
        db.add(account)
    account.username = body.username
    account.password_enc = encrypt_platform_password(body.password)
    apply_sync_result(db, account, items, "", complete)
    db.commit()
    return {"ok": True, "status": "ok", "count": len(items)}


@app.delete("/sync/platform-account/{platform}")
def unbind_platform_account(platform: str,
                            user: User = Depends(get_current_user),
                            db: Session = Depends(get_db)) -> dict:
    """解绑：删账号凭据 + 该平台同步来的全部作业（端侧下次拉取对齐清掉）"""
    account = db.scalar(select(PlatformAccount).where(
        PlatformAccount.user_id == user.id, PlatformAccount.platform == platform))
    if account is not None:
        db.delete(account)
    db.query(SyncedAssignment).filter(
        SyncedAssignment.user_id == user.id,
        SyncedAssignment.platform == platform).delete()
    db.commit()
    return {"ok": True}


@app.get("/sync/assignments", response_model=AssignmentsOut)
def get_assignments(user: User = Depends(get_current_user),
                    db: Session = Depends(get_db)) -> AssignmentsOut:
    """端侧拉取：平台作业全量 + 各账号健康状态（设置页展示/登录失效提示的数据源）"""
    rows = db.scalars(select(SyncedAssignment).where(
        SyncedAssignment.user_id == user.id).limit(300)).all()
    accounts = db.scalars(select(PlatformAccount).where(
        PlatformAccount.user_id == user.id)).all()
    return AssignmentsOut(
        assignments=[
            AssignmentOut(key=r.external_key, title=r.title, courseName=r.course_name,
                          dueDate=r.due_date.strftime("%Y-%m-%d %H:%M") if r.due_date else None,
                          isDone=r.is_done)
            for r in rows
        ],
        accounts=[
            AccountStatusOut(platform=a.platform, username=a.username, status=a.status,
                             lastError=a.last_error,
                             lastSyncAt=a.last_sync_at.isoformat() if a.last_sync_at else None)
            for a in accounts
        ],
    )


@app.post("/sync/assignments/refresh")
def refresh_assignments(user: User = Depends(get_current_user),
                        db: Session = Depends(get_db)) -> dict:
    """手动触发一次已绑定账号的同步（设置页"立即刷新"按钮；轮询循环之外的即时通道）"""
    accounts = db.scalars(select(PlatformAccount).where(
        PlatformAccount.user_id == user.id)).all()
    summary = []
    for account in accounts:
        if account.platform in ("chaoxing", "zhihuishu"):
            # 学习通/智慧树协议均已下沉 iOS 端直连（服务器出口分别被学习通风控、
            # 智慧树阿里云 WAF 拦截），服务器不代拉；
            # 端侧"立即刷新"自己跑两个平台并 push，这里只回读账号当前状态
            summary.append({"platform": account.platform, "status": account.status,
                            "count": None, "error": None})
            continue
        items, complete, error = run_sync(account.platform, account.username,
                                          decrypt_platform_password(account.password_enc))
        apply_sync_result(db, account, items, error, complete)
        summary.append({"platform": account.platform, "status": status_for(error),
                        "count": len(items), "error": error or None})
    db.commit()
    return {"ok": True, "results": summary}


@app.post("/sync/assignments/push")
def push_assignments(body: AssignmentPushIn,
                     user: User = Depends(get_current_user),
                     db: Session = Depends(get_db)) -> dict:
    """端侧直连学习通拉到的作业上报入库。

    学习通对机房出口 IP 风控全拦（passport 302 循环 + mooc1 403），协议下沉 iOS 端跑
    （手机网络出口不拦），拉完 push 给服务器落库——agent 工具与多端仍读这一份。
    服务器只记账号名与健康状态，学习通密码只存手机 Keychain（password_enc 留空）。"""
    account = db.scalar(select(PlatformAccount).where(
        PlatformAccount.user_id == user.id, PlatformAccount.platform == body.platform))
    if account is None:
        account = PlatformAccount(user_id=user.id, platform=body.platform,
                                  username=body.username, password_enc="")
        db.add(account)
    account.username = body.username
    account.password_enc = ""   # 端侧托管凭据，服务器不留
    items = [{"key": i.key, "title": i.title, "courseName": i.courseName,
              "dueDate": i.dueDate, "isDone": i.isDone} for i in body.items]
    apply_sync_result(db, account, items, body.error, body.complete)
    db.commit()
    return {"ok": True, "count": len(items)}


# ── 智慧树扫码绑定（账密登录强制滑块，扫码是唯一协议可行路径）──────────
@app.post("/sync/platform-qr/start")
def platform_qr_start(user: User = Depends(get_current_user)) -> dict:
    """生成智慧树扫码登录二维码：{qrId, image(base64 PNG), expiresIn(秒)}"""
    return qr_start(user.id)


@app.get("/sync/platform-qr/{qr_id}")
def platform_qr_status(qr_id: str, user: User = Depends(get_current_user),
                       db: Session = Depends(get_db)) -> dict:
    """轮询扫码状态：waiting/scanned/confirmed/expired/canceled/failed。
    confirmed 即已完成绑定+首拉（服务器一次性做完，端侧刷状态即可）"""
    return qr_status(db, user.id, qr_id)


# ── 异步任务（Muse 式"关掉 App 还在干活"）──────────────
@app.get("/agent/tasks", response_model=TasksOut)
def list_agent_tasks(user: User = Depends(get_current_user),
                     db: Session = Depends(get_db)) -> TasksOut:
    """任务中心：全部任务（active 在前）+ 每任务未读数 + 结果时间线（最近在前，≤20 条）"""
    tasks = db.scalars(
        select(AgentTask).where(AgentTask.user_id == user.id)
        .order_by(AgentTask.status.asc(), AgentTask.id.desc()).limit(100)
    ).all()
    by_task: dict[int, list[AgentTaskResult]] = {}
    if tasks:
        rows = db.scalars(
            select(AgentTaskResult).where(AgentTaskResult.task_id.in_([t.id for t in tasks]))
            .order_by(AgentTaskResult.id.desc()).limit(500)
        ).all()
        for r in rows:
            by_task.setdefault(r.task_id, []).append(r)
    out = []
    for t in tasks:
        results = by_task.get(t.id, [])[:20]
        out.append(AgentTaskOut(
            id=t.id, title=t.title, scheduleKind=t.schedule_kind,
            runTime=t.run_time,
            runAt=t.run_at.strftime("%Y-%m-%d %H:%M") if t.run_at else None,
            status=t.status, lastError=t.last_error,
            unreadCount=sum(1 for r in results if not r.is_read),
            results=[TaskResultOut(id=r.id, content=r.content, isRead=r.is_read,
                                   createdAt=r.created_at.isoformat()) for r in results],
        ))
    return TasksOut(tasks=out)


@app.post("/agent/tasks/read")
def mark_tasks_read(body: TaskReadIn, user: User = Depends(get_current_user),
                    db: Session = Depends(get_db)) -> dict:
    """把拉取过的任务结果标记已读（iOS badge 去重的数据源；user_id 过滤防越权）"""
    marked = 0
    if body.result_ids:
        rows = db.scalars(
            select(AgentTaskResult).where(AgentTaskResult.user_id == user.id,
                                          AgentTaskResult.id.in_(body.result_ids))
        ).all()
        for r in rows:
            if not r.is_read:
                r.is_read = True
                marked += 1
        db.commit()
    return {"ok": True, "marked": marked}


# ── 教材比价（AI 联网搜价）──────────────────────────────
@app.get("/campus/textbook/prices")
async def textbook_prices(q: str = Query(..., min_length=1, max_length=80),
                          user: User = Depends(get_current_user),
                          db: Session = Depends(get_db)) -> dict:
    """搜某本书在各大购物平台的价格，返回结构化列表 + 最低价平台。"""
    return await compare_book_prices(q)


@app.delete("/agent/tasks/{task_id}")
def cancel_agent_task(task_id: int, user: User = Depends(get_current_user),
                      db: Session = Depends(get_db)) -> dict:
    """取消任务（软删：status=cancelled，历史保留展示在"已结束"段）；非本人 → 404"""
    t = db.get(AgentTask, task_id)
    if t is None or t.user_id != user.id:
        raise HTTPException(status_code=404, detail="任务不存在")
    if t.status == "active":
        t.status = "cancelled"
        db.commit()
    return {"ok": True}


# ── 宠物任务（到点自动生成消息推送；管理+审计页数据源）────
@app.get("/agent/pet-tasks")
def list_pet_tasks(user: User = Depends(get_current_user),
                   db: Session = Depends(get_db)) -> dict:
    """宠物任务列表 + 每任务最近生成流水（审计页"宠物最近做了什么"用）"""
    tasks = db.scalars(
        select(PetTask).where(PetTask.user_id == user.id)
        .order_by(PetTask.active.desc(), PetTask.next_run_at).limit(20)
    ).all()
    by_task: dict[int, list[PetTaskResult]] = {}
    if tasks:
        rows = db.scalars(
            select(PetTaskResult).where(PetTaskResult.task_id.in_([t.id for t in tasks]))
            .order_by(PetTaskResult.id.desc()).limit(200)
        ).all()
        for r in rows:
            by_task.setdefault(r.task_id, []).append(r)
    out = []
    for t in tasks:
        out.append({
            "id": t.id, "title": t.title, "prompt": t.prompt,
            "scheduleKind": t.schedule_kind, "runTime": t.run_time,
            "runWeekday": t.run_weekday, "active": t.active,
            "lastError": t.last_error,
            "nextRunAt": t.next_run_at.strftime("%Y-%m-%d %H:%M"),
            "results": [{"id": r.id, "title": r.title, "content": r.content,
                         "createdAt": r.created_at.isoformat()}
                        for r in by_task.get(t.id, [])[:10]],
        })
    return {"tasks": out}


@app.delete("/agent/pet-tasks/{task_id}")
def deactivate_pet_task(task_id: int, user: User = Depends(get_current_user),
                        db: Session = Depends(get_db)) -> dict:
    """停用宠物任务（软删 active=False，生成流水保留）；非本人 → 404"""
    t = db.get(PetTask, task_id)
    if t is None or t.user_id != user.id:
        raise HTTPException(status_code=404, detail="任务不存在")
    t.active = False
    db.commit()
    return {"ok": True}


# ── 主动关怀（AI 晨报）────────────────────────────────
@app.get("/agent/daily-brief", response_model=DailyBriefOut)
async def daily_brief(target: date | None = None,
                      user: User = Depends(get_current_user),
                      db: Session = Depends(get_db)) -> DailyBriefOut:
    """生成当日晨报：课表 + DDL + 天气 + 待取快递 + 长期记忆 → 宠物口吻 2~3 句。

    当日唯一（重复请求命中当日缓存直接返回）；LLM 失败时降级为
    模板拼接文案——端侧永远有内容可排，天气模板通知照常兜底。"""
    day = target or date.today()
    cached = db.scalar(select(DailyBrief).where(DailyBrief.user_id == user.id,
                                                DailyBrief.brief_date == day))
    if cached is not None:
        return DailyBriefOut(date=day.isoformat(), brief=cached.content)

    # 汇总素材（复用工具实现：它们返回的就是模型能读懂的文本）
    schedule = await _today_schedule({}, user, db)
    homework = await _pending_homeworks({}, user, db)
    weather = await _weather({}, user, db)
    parcel_count = db.scalar(
        select(func.count()).select_from(Parcel)
        .where(Parcel.user_id == user.id, Parcel.is_picked.is_(False))
    ) or 0
    week = current_week_number(user.semester_start_date)
    mem_rows = db.scalars(
        select(MemoryEntry).where(MemoryEntry.user_id == user.id,
                                  MemoryEntry.superseded_by.is_(None))
        .order_by(MemoryEntry.id.desc()).limit(3)
    ).all()
    mem_texts = [t for r in mem_rows if (t := decrypt_memory(user.id, r.content))]
    memory_text = "；".join(mem_texts) if mem_texts else "暂无长期记忆"

    system = (
        "你是大学生口袋宠物管家，性格元气、说话像小动物，偶尔用叠词。"
        "根据给定的课表/作业/天气/快递/记忆素材，写一段不超过60字的早安晨报："
        "先一句天气或课表提醒，再一句最要紧的事（DDL/取件），最后一句鼓励。"
        "不要罗列全部信息，只挑最关键的；不要用 emoji 以外的符号标记；直接输出正文。"
    )
    user_prompt = (
        f"目标日期：{day.isoformat()}（学期第{week or '?'}周）\n"
        f"今日课表：{schedule}\n未完成作业：{homework}\n"
        f"天气：{weather}\n待取快递：{parcel_count} 个\n"
        f"关于主人的记忆：{memory_text}"
    )
    brief = ""
    try:
        brief = (await _cheap_llm(system, user_prompt)).strip()[:500]
    except Exception:  # noqa: BLE001 —— LLM 抖动不阻塞接口，模板兜底
        brief = ""
    if not brief:
        first_line = schedule.splitlines()[-1] if "\n" in schedule else schedule
        brief = f"{weather} {first_line}".strip() or "今天也要元气满满哦！"

    if cached is None:
        db.add(DailyBrief(user_id=user.id, brief_date=day, content=brief))
    else:
        cached.content = brief
    db.commit()
    return DailyBriefOut(date=day.isoformat(), brief=brief)


# ── 主动关怀（DDL 前夜分析）──────────────────────────
@app.post("/agent/ddl-advice")
async def ddl_advice(body: DDLAdviceIn,
                     user: User = Depends(get_current_user),
                     db: Session = Depends(get_db)) -> dict:
    """DDL 前夜主动分析：端侧把"明天截止"的未完成作业推上来，
    服务端一次 LLM 批量生成每条的前夜提醒（剩余时间 + 行动建议）。

    缓存：key = 批次内容哈希（当日失效）——同一天同样的清单重复拉取零 LLM 开销；
    LLM 失败返回空 advices，端侧回落静态三级轰炸文案，提醒永不缺席。"""
    items = [h for h in body.homeworks if h.title.strip()][:8]
    if not items:
        return {"advices": {}}

    key = hashlib.sha1(
        ("ddl|" + date.today().isoformat() + "|"
         + "|".join(sorted(f"{h.id}:{h.title}:{h.dueDate or ''}" for h in items))
         ).encode()
    ).hexdigest()
    cached = db.scalar(select(ProactiveBrief).where(ProactiveBrief.key == key))
    if cached is not None:
        try:
            return {"advices": json.loads(cached.content)}
        except ValueError:
            pass  # 毒缓存当作未命中重新生成

    lines = [f"- id={h.id}：《{h.title}》"
             + (f"（{h.courseName}）" if h.courseName else "")
             + (f" 截止 {h.dueDate}" if h.dueDate else "（截止时间未填）")
             for h in items]
    system = (
        "你是大学生的宠物学习管家。现在是作业截止的前夜。"
        "根据每条作业的截止时间算出剩余小时数，为每条写一句不超过45字的前夜提醒："
        "先点出剩余时间是否充裕，再给一条具体可执行的建议（如先做框架/先写实验部分）。"
        "只输出 JSON 对象：{\"<id>\": \"<提醒文案>\"}，不要输出任何其他内容。"
    )
    try:
        raw = await _cheap_llm(system, "明天截止的作业：\n" + "\n".join(lines))
        obj = json.loads(raw[raw.find("{"): raw.rfind("}") + 1])
        advices = {str(k): str(v).strip()[:120]
                   for k, v in obj.items() if isinstance(v, (str, int, float)) and str(v).strip()}
    except Exception:  # noqa: BLE001 —— LLM 抖动不阻塞接口，端侧有静态兜底
        advices = {}

    if advices:
        if cached is not None:
            cached.content = json.dumps(advices, ensure_ascii=False)
        else:
            db.add(ProactiveBrief(key=key, content=json.dumps(advices, ensure_ascii=False)))
        db.commit()
    return {"advices": advices}


# ── 主动关怀（每周学习周报）──────────────────────────
@app.post("/agent/weekly-brief")
async def weekly_brief(body: WeeklyBriefIn,
                       user: User = Depends(get_current_user),
                       db: Session = Depends(get_db)) -> dict:
    """周末学习周报：端侧汇总本周账单/作业/步数统计推上来，
    服务端一次 LLM 生成宠物口吻周报（约 150 字）。

    缓存：key = weekly|user|周起始日 —— 当周唯一，首次生成为准
    （周日当天端侧 refreshAll 触发，20:00 弹的是首版文案，同周重复拉取零 LLM 开销）；
    LLM 失败返回模板拼接文案，端侧永远有内容可排。"""
    week_start = str(body.stats.get("weekStart") or date.today().isoformat())
    key = f"weekly|u{user.id}|{week_start}"
    cached = db.scalar(select(ProactiveBrief).where(ProactiveBrief.key == key))
    if cached is not None:
        return {"brief": cached.content}

    system = (
        "你是大学生口袋宠物管家，性格元气、说话像小动物，偶尔用叠词。"
        "根据给定的本周统计 JSON（账单/作业/步数/课程），写一段不超过150字的周末周报："
        "先一句肯定本周成果（作业完成或步数），再一句消费观察（哪个分类花得最多，顺带温馨提醒），"
        "最后一句下周鼓励。挑关键说，不要罗列全部数字；用 emoji，直接输出正文。"
    )
    brief = ""
    try:
        brief = (await _cheap_llm(system, json.dumps(body.stats, ensure_ascii=False))).strip()[:480]
    except Exception:  # noqa: BLE001 —— LLM 抖动不阻塞接口，模板兜底
        brief = ""
    if not brief:
        s_stats = body.stats
        try:
            total = float(s_stats.get("ledgerTotal") or 0)
            cnt = int(s_stats.get("ledgerCount") or 0)
            done = int(s_stats.get("homeworkCompletedThisWeek") or 0)
            steps = int(s_stats.get("stepsTotal") or 0)
            top = f"，其中{s_stats['ledgerTop3'][0]}" if s_stats.get("ledgerTop3") else ""
            brief = (f"本周消费 ¥{total:.0f}（{cnt} 笔）{top}；"
                     f"完成作业 {done} 件，走了 {steps} 步。下周也一起加油哦！")
        except (TypeError, ValueError):
            brief = "这一周辛苦啦！下周也一起元气满满地加油哦！"

    db.add(ProactiveBrief(key=key, content=brief))
    db.commit()
    return {"brief": brief}
