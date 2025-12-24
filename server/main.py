from fastapi import FastAPI, HTTPException, Depends, WebSocket, WebSocketDisconnect, Security
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import create_engine, Column, Integer, String, Boolean, ForeignKey
from sqlalchemy.orm import declarative_base
from sqlalchemy.orm import sessionmaker, Session, relationship
from pydantic import BaseModel, EmailStr
import bcrypt
from jose import JWTError, jwt
from datetime import datetime, timedelta
from typing import Optional, Dict, List
import json
import uuid

# Database setup
SQLALCHEMY_DATABASE_URL = "sqlite:///./callme.db"
engine = create_engine(SQLALCHEMY_DATABASE_URL, connect_args={"check_same_thread": False})
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)
Base = declarative_base()

# Password hashing - using bcrypt directly

# JWT settings
SECRET_KEY = "your-secret-key-change-in-production"
ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = 30

app = FastAPI(title="CallMe Server")

# CORS middleware
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Database Models
class User(Base):
    __tablename__ = "users"
    
    id = Column(Integer, primary_key=True, index=True)
    username = Column(String, unique=True, index=True)
    email = Column(String, unique=True, index=True)
    hashed_password = Column(String)
    is_active = Column(Boolean, default=True)
    biometric_enabled = Column(Boolean, default=False)  # Флаг включения биометрии
    avatar_url = Column(String, nullable=True)  # URL аватара пользователя
    
    contacts = relationship("Contact", foreign_keys="Contact.user_id", back_populates="user")
    contact_of = relationship("Contact", foreign_keys="Contact.contact_id", back_populates="contact")

class Contact(Base):
    __tablename__ = "contacts"
    
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"))
    contact_id = Column(Integer, ForeignKey("users.id"))
    is_accepted = Column(Boolean, default=False)
    
    user = relationship("User", foreign_keys=[user_id], back_populates="contacts")
    contact = relationship("User", foreign_keys=[contact_id], back_populates="contact_of")

# Create tables
Base.metadata.create_all(bind=engine)

# Pydantic models
class UserCreate(BaseModel):
    username: str
    email: EmailStr
    password: str

class UserLogin(BaseModel):
    username: str
    password: str

class BiometricLogin(BaseModel):
    username: str

class UserResponse(BaseModel):
    id: int
    username: str
    email: str
    avatar_url: Optional[str] = None
    
    class Config:
        from_attributes = True

class UserUpdate(BaseModel):
    username: Optional[str] = None
    email: Optional[str] = None

class PasswordChange(BaseModel):
    old_password: str
    new_password: str
    confirm_password: str

class AvatarUpload(BaseModel):
    avatar_url: str

class AccountDelete(BaseModel):
    password: str

class ContactAdd(BaseModel):
    username: str

class ContactResponse(BaseModel):
    id: int
    username: str
    email: str
    is_accepted: bool
    avatar_url: Optional[str] = None
    
    class Config:
        from_attributes = True

class Token(BaseModel):
    access_token: str
    token_type: str
    user: UserResponse

# WebSocket connection manager
class ConnectionManager:
    def __init__(self):
        self.active_connections: Dict[str, WebSocket] = {}
        self.user_connections: Dict[int, str] = {}  # user_id -> connection_id
    
    async def connect(self, websocket: WebSocket, connection_id: str, user_id: int):
        # WebSocket already accepted in endpoint
        # If user already has a connection, disconnect the old one
        if user_id in self.user_connections:
            old_connection_id = self.user_connections[user_id]
            if old_connection_id in self.active_connections:
                try:
                    await self.active_connections[old_connection_id].close(code=1000, reason="New connection")
                except:
                    pass
                del self.active_connections[old_connection_id]
            print(f"Disconnected old connection for user {user_id}: {old_connection_id}")
        
        self.active_connections[connection_id] = websocket
        self.user_connections[user_id] = connection_id
        print(f"User {user_id} connected with connection_id {connection_id}")
        print(f"Active connections: {len(self.active_connections)}, Users: {list(self.user_connections.keys())}")
        print(f"Full user_connections mapping: {self.user_connections}")
    
    def disconnect(self, connection_id: str, user_id: int):
        if connection_id in self.active_connections:
            del self.active_connections[connection_id]
        # Only remove user from user_connections if this connection_id is still the current one
        # (to avoid removing user when old connection is closed after new one is established)
        if user_id in self.user_connections and self.user_connections[user_id] == connection_id:
            del self.user_connections[user_id]
        print(f"User {user_id} disconnected (connection_id: {connection_id})")
        print(f"Active connections: {len(self.active_connections)}, Users: {list(self.user_connections.keys())}")
    
    async def send_personal_message(self, message: dict, connection_id: str):
        if connection_id in self.active_connections:
            try:
                await self.active_connections[connection_id].send_json(message)
                print(f"Message sent to connection_id {connection_id}: {message.get('type')}")
            except Exception as e:
                print(f"Error sending message to {connection_id}: {e}")
        else:
            print(f"Connection {connection_id} not found")
    
    async def send_to_user(self, message: dict, user_id: int):
        if user_id in self.user_connections:
            connection_id = self.user_connections[user_id]
            print(f"Sending message type '{message.get('type')}' to user {user_id} via connection {connection_id}")
            await self.send_personal_message(message, connection_id)
            return True
        else:
            print(f"User {user_id} is not connected. Available users: {list(self.user_connections.keys())}")
            print(f"Current user_connections mapping: {self.user_connections}")
            return False

manager = ConnectionManager()

# Helper functions
def get_password_hash(password: str) -> str:
    # Hash password using bcrypt
    password_bytes = password.encode('utf-8')
    salt = bcrypt.gensalt()
    hashed = bcrypt.hashpw(password_bytes, salt)
    return hashed.decode('utf-8')

def verify_password(plain_password: str, hashed_password: str) -> bool:
    # Verify password using bcrypt
    password_bytes = plain_password.encode('utf-8')
    hashed_bytes = hashed_password.encode('utf-8')
    return bcrypt.checkpw(password_bytes, hashed_bytes)

def create_access_token(data: dict, expires_delta: Optional[timedelta] = None):
    to_encode = data.copy()
    if expires_delta:
        expire = datetime.utcnow() + expires_delta
    else:
        expire = datetime.utcnow() + timedelta(minutes=15)
    to_encode.update({"exp": expire})
    encoded_jwt = jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)
    return encoded_jwt

security = HTTPBearer()

def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()

def get_current_user(
    credentials: HTTPAuthorizationCredentials = Security(security),
    db: Session = Depends(get_db)
):
    token = credentials.credentials
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        user_id_str = payload.get("sub")
        if user_id_str is None:
            raise HTTPException(status_code=401, detail="Invalid token: missing user id")
        user_id: int = int(user_id_str)
    except jwt.ExpiredSignatureError:
        raise HTTPException(status_code=401, detail="Token expired")
    except JWTError as e:
        raise HTTPException(status_code=401, detail=f"Invalid token: {str(e)}")
    except Exception as e:
        raise HTTPException(status_code=401, detail=f"Token validation error: {str(e)}")
    
    user = db.query(User).filter(User.id == user_id).first()
    if user is None:
        raise HTTPException(status_code=401, detail="User not found")
    return user

# API Routes
@app.post("/api/register")
async def register(user_data: UserCreate, db: Session = Depends(get_db)):
    try:
        # Check if user exists
        db_user = db.query(User).filter(
            (User.username == user_data.username) | (User.email == user_data.email)
        ).first()
        if db_user:
            raise HTTPException(status_code=400, detail="Username or email already registered")
        
        # Create new user
        hashed_password = get_password_hash(user_data.password)
        db_user = User(
            username=user_data.username,
            email=user_data.email,
            hashed_password=hashed_password
        )
        db.add(db_user)
        db.commit()
        db.refresh(db_user)
        
        # Create token
        access_token_expires = timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
        access_token = create_access_token(
            data={"sub": str(db_user.id)}, expires_delta=access_token_expires
        )
        
        return {
            "access_token": access_token,
            "token_type": "bearer",
            "user": {
                "id": db_user.id,
                "username": db_user.username,
                "email": db_user.email,
                "avatar_url": db_user.avatar_url
            }
        }
    except HTTPException:
        raise
    except Exception as e:
        db.rollback()
        import traceback
        print(f"Registration error: {traceback.format_exc()}")
        raise HTTPException(status_code=500, detail=f"Registration failed: {str(e)}")

@app.post("/api/login")
async def login(user_data: UserLogin, db: Session = Depends(get_db)):
    user = db.query(User).filter(User.username == user_data.username).first()
    if not user or not verify_password(user_data.password, user.hashed_password):
        raise HTTPException(status_code=401, detail="Incorrect username or password")
    
    access_token_expires = timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
    access_token = create_access_token(
        data={"sub": str(user.id)}, expires_delta=access_token_expires
    )
    
    return {
        "access_token": access_token,
        "token_type": "bearer",
        "user": {
            "id": user.id,
            "username": user.username,
            "email": user.email,
            "avatar_url": user.avatar_url
        }
    }

@app.get("/api/me", response_model=UserResponse)
async def get_current_user_info(current_user: User = Depends(get_current_user)):
    return UserResponse(
        id=current_user.id,
        username=current_user.username,
        email=current_user.email,
        avatar_url=current_user.avatar_url
    )

@app.put("/api/profile/update")
async def update_profile(
    user_update: UserUpdate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Обновить профиль пользователя"""
    # Проверка уникальности username
    if user_update.username and user_update.username != current_user.username:
        existing_user = db.query(User).filter(User.username == user_update.username).first()
        if existing_user:
            raise HTTPException(status_code=400, detail="Username already taken")
        current_user.username = user_update.username
    
    # Проверка уникальности email
    if user_update.email and user_update.email != current_user.email:
        existing_user = db.query(User).filter(User.email == user_update.email).first()
        if existing_user:
            raise HTTPException(status_code=400, detail="Email already taken")
        current_user.email = user_update.email
    
    db.commit()
    db.refresh(current_user)
    
    return UserResponse(
        id=current_user.id,
        username=current_user.username,
        email=current_user.email,
        avatar_url=current_user.avatar_url
    )

@app.post("/api/profile/change-password")
async def change_password(
    password_data: PasswordChange,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Изменить пароль пользователя"""
    # Проверка старого пароля
    if not verify_password(password_data.old_password, current_user.hashed_password):
        raise HTTPException(status_code=401, detail="Incorrect old password")
    
    # Проверка совпадения новых паролей
    if password_data.new_password != password_data.confirm_password:
        raise HTTPException(status_code=400, detail="New passwords do not match")
    
    # Проверка длины пароля
    if len(password_data.new_password) < 6:
        raise HTTPException(status_code=400, detail="Password must be at least 6 characters")
    
    # Обновление пароля
    current_user.hashed_password = get_password_hash(password_data.new_password)
    db.commit()
    
    return {"message": "Password changed successfully"}

@app.delete("/api/profile/avatar")
async def delete_avatar(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Удалить аватар пользователя"""
    current_user.avatar_url = None
    db.commit()
    
    return {"message": "Avatar deleted successfully"}

@app.post("/api/profile/avatar")
async def upload_avatar(
    avatar_data: AvatarUpload,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Обновить аватар пользователя"""
    current_user.avatar_url = avatar_data.avatar_url
    db.commit()
    db.refresh(current_user)
    
    return UserResponse(
        id=current_user.id,
        username=current_user.username,
        email=current_user.email,
        avatar_url=current_user.avatar_url
    )

@app.delete("/api/profile/delete")
async def delete_account(
    delete_data: AccountDelete,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Удалить аккаунт пользователя"""
    # Проверка пароля
    if not verify_password(delete_data.password, current_user.hashed_password):
        raise HTTPException(status_code=401, detail="Incorrect password")
    
    # Удаляем все контакты пользователя
    db.query(Contact).filter(
        (Contact.user_id == current_user.id) | (Contact.contact_id == current_user.id)
    ).delete()
    
    # Удаляем пользователя
    db.delete(current_user)
    db.commit()
    
    return {"message": "Account deleted successfully"}

@app.post("/api/biometric/enable")
async def enable_biometric(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Включить биометрию для текущего пользователя"""
    current_user.biometric_enabled = True
    db.commit()
    return {"message": "Biometric enabled", "biometric_enabled": True}

@app.post("/api/biometric/disable")
async def disable_biometric(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Отключить биометрию для текущего пользователя"""
    current_user.biometric_enabled = False
    db.commit()
    return {"message": "Biometric disabled", "biometric_enabled": False}

@app.post("/api/login/biometric")
async def login_with_biometric(
    login_data: BiometricLogin,
    db: Session = Depends(get_db)
):
    """Вход по логину + биометрии (биометрия проверяется на клиенте)"""
    user = db.query(User).filter(User.username == login_data.username).first()
    
    if not user:
        raise HTTPException(status_code=401, detail="User not found")
    
    if not user.biometric_enabled:
        raise HTTPException(
            status_code=403, 
            detail="Biometric authentication is not enabled for this account. Please enable it first or login with password."
        )
    
    # Создаем токен для пользователя
    access_token_expires = timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
    access_token = create_access_token(
        data={"sub": str(user.id)}, expires_delta=access_token_expires
    )
    
    return {
        "access_token": access_token,
        "token_type": "bearer",
        "user": {
            "id": user.id,
            "username": user.username,
            "email": user.email,
            "avatar_url": user.avatar_url
        }
    }

@app.post("/api/contacts/add")
async def add_contact(
    contact_data: ContactAdd,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Find contact user
    contact_user = db.query(User).filter(User.username == contact_data.username).first()
    if not contact_user:
        raise HTTPException(status_code=404, detail="User not found")
    
    if contact_user.id == current_user.id:
        raise HTTPException(status_code=400, detail="Cannot add yourself as contact")
    
    # Check if contact request already exists (in any direction)
    existing_contact = db.query(Contact).filter(
        ((Contact.user_id == current_user.id) & (Contact.contact_id == contact_user.id)) |
        ((Contact.user_id == contact_user.id) & (Contact.contact_id == current_user.id))
    ).first()
    
    if existing_contact:
        if existing_contact.is_accepted:
            raise HTTPException(status_code=400, detail="Contact already exists")
        elif existing_contact.user_id == current_user.id:
            raise HTTPException(status_code=400, detail="Friend request already sent")
        else:
            raise HTTPException(status_code=400, detail="Friend request already received")
    
    # Create friend request (pending)
    contact = Contact(
        user_id=current_user.id,
        contact_id=contact_user.id,
        is_accepted=False  # Pending until accepted
    )
    db.add(contact)
    db.commit()
    db.refresh(contact)
    
    # Send WebSocket notification to the recipient
    notification_sent = await manager.send_to_user({
        "type": "friend_request_received",
        "request_id": contact.id,
        "from_user_id": current_user.id,
        "from_username": current_user.username,
        "from_email": current_user.email
    }, contact_user.id)
    
    if notification_sent:
        print(f"Friend request notification sent to user {contact_user.id}")
    else:
        print(f"Warning: Could not send friend request notification to user {contact_user.id} (user may be offline)")
    
    return {"message": "Friend request sent successfully"}

@app.post("/api/contacts/accept/{request_id}")
async def accept_contact_request(
    request_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Find the friend request
    contact_request = db.query(Contact).filter(
        Contact.id == request_id,
        Contact.contact_id == current_user.id,
        Contact.is_accepted == False
    ).first()
    
    if not contact_request:
        raise HTTPException(status_code=404, detail="Friend request not found")
    
    # Accept the request
    contact_request.is_accepted = True
    
    # Create reverse contact (so both users see each other)
    reverse_contact = db.query(Contact).filter(
        Contact.user_id == current_user.id,
        Contact.contact_id == contact_request.user_id
    ).first()
    
    if not reverse_contact:
        reverse_contact = Contact(
            user_id=current_user.id,
            contact_id=contact_request.user_id,
            is_accepted=True
        )
        db.add(reverse_contact)
    
    db.commit()
    
    # Get requester info for notification
    requester = db.query(User).filter(User.id == contact_request.user_id).first()
    
    # Send WebSocket notification to the requester
    notification_sent = await manager.send_to_user({
        "type": "friend_request_accepted",
        "from_user_id": current_user.id,
        "from_username": current_user.username,
        "from_email": current_user.email,
        "contact_id": current_user.id
    }, contact_request.user_id)
    
    if notification_sent:
        print(f"Friend request accepted notification sent to user {contact_request.user_id}")
    else:
        print(f"Warning: Could not send friend request accepted notification to user {contact_request.user_id} (user may be offline)")
    
    return {"message": "Friend request accepted"}

@app.post("/api/contacts/reject/{request_id}")
async def reject_contact_request(
    request_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Find the friend request
    contact_request = db.query(Contact).filter(
        Contact.id == request_id,
        Contact.contact_id == current_user.id,
        Contact.is_accepted == False
    ).first()
    
    if not contact_request:
        raise HTTPException(status_code=404, detail="Friend request not found")
    
    requester_id = contact_request.user_id
    db.delete(contact_request)
    db.commit()
    
    # Send WebSocket notification to the requester
    await manager.send_to_user({
        "type": "friend_request_rejected",
        "from_user_id": current_user.id,
        "from_username": current_user.username
    }, requester_id)
    
    return {"message": "Friend request rejected"}

@app.get("/api/contacts/requests/incoming")
async def get_incoming_requests(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Get pending requests sent to current user
    requests = db.query(Contact).filter(
        Contact.contact_id == current_user.id,
        Contact.is_accepted == False
    ).all()
    
    result = []
    for req in requests:
        requester = db.query(User).filter(User.id == req.user_id).first()
        if requester:
            result.append({
                "id": req.id,
                "username": requester.username,
                "email": requester.email,
                "user_id": requester.id
            })
    
    return result

@app.get("/api/contacts/requests/outgoing")
async def get_outgoing_requests(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Get pending requests sent by current user
    requests = db.query(Contact).filter(
        Contact.user_id == current_user.id,
        Contact.is_accepted == False
    ).all()
    
    result = []
    for req in requests:
        target = db.query(User).filter(User.id == req.contact_id).first()
        if target:
            result.append({
                "id": req.id,
                "username": target.username,
                "email": target.email,
                "user_id": target.id
            })
    
    return result

@app.delete("/api/contacts/requests/{request_id}")
async def cancel_friend_request(
    request_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Find the outgoing friend request
    contact_request = db.query(Contact).filter(
        Contact.id == request_id,
        Contact.user_id == current_user.id,
        Contact.is_accepted == False
    ).first()
    
    if not contact_request:
        raise HTTPException(status_code=404, detail="Friend request not found")
    
    target_user_id = contact_request.contact_id
    db.delete(contact_request)
    db.commit()
    
    # Send WebSocket notification to the target user
    await manager.send_to_user({
        "type": "friend_request_cancelled",
        "from_user_id": current_user.id,
        "from_username": current_user.username,
        "request_id": request_id
    }, target_user_id)
    
    return {"message": "Friend request cancelled"}

@app.get("/api/contacts")
async def get_contacts(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Get only accepted contacts
    contacts = db.query(Contact).filter(
        Contact.user_id == current_user.id,
        Contact.is_accepted == True
    ).all()
    
    result = []
    for contact in contacts:
        contact_user = db.query(User).filter(User.id == contact.contact_id).first()
        if contact_user:
            result.append({
                "id": contact_user.id,
                "username": contact_user.username,
                "email": contact_user.email,
                "is_accepted": contact.is_accepted,
                "avatar_url": contact_user.avatar_url
            })
    
    return result

@app.delete("/api/contacts/{contact_id}")
async def delete_contact(
    contact_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Find the contact relationship (accepted contacts only)
    contact = db.query(Contact).filter(
        Contact.user_id == current_user.id,
        Contact.contact_id == contact_id,
        Contact.is_accepted == True
    ).first()
    
    if not contact:
        raise HTTPException(status_code=404, detail="Contact not found")
    
    # Delete the reverse contact as well (so both users remove each other)
    reverse_contact = db.query(Contact).filter(
        Contact.user_id == contact_id,
        Contact.contact_id == current_user.id,
        Contact.is_accepted == True
    ).first()
    
    db.delete(contact)
    if reverse_contact:
        db.delete(reverse_contact)
    db.commit()
    
    # Send WebSocket notification to the other user
    notification_sent = await manager.send_to_user({
        "type": "contact_deleted",
        "from_user_id": current_user.id,
        "from_username": current_user.username,
        "contact_id": current_user.id
    }, contact_id)
    
    if notification_sent:
        print(f"Contact deleted notification sent to user {contact_id}")
    else:
        print(f"Warning: Could not send contact deleted notification to user {contact_id} (user may be offline)")
    
    return {"message": "Contact deleted successfully"}

# WebSocket endpoint for signaling
@app.websocket("/ws/{connection_id}")
async def websocket_endpoint(websocket: WebSocket, connection_id: str):
    user_id = None
    client_ip = websocket.client.host if websocket.client else "unknown"
    try:
        # Accept WebSocket connection first
        await websocket.accept()
        print(f"WebSocket connection accepted: {connection_id} from {client_ip}")
        
        # Wait for authentication
        data = await websocket.receive_json()
        print(f"Received auth message: {data.get('type')} from connection {connection_id}")
        
        if data.get("type") == "auth":
            token = data.get("token")
            try:
                payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
                user_id_str = payload.get("sub")
                if not user_id_str:
                    print(f"No user_id in token for connection {connection_id}")
                    await websocket.close(code=1008, reason="Invalid token")
                    return
                user_id = int(user_id_str)
                print(f"Authenticated user: {user_id} with connection_id: {connection_id} from {client_ip}")
            except (JWTError, ValueError, TypeError) as e:
                print(f"JWT decode error for connection {connection_id}: {e}")
                await websocket.close(code=1008, reason="Invalid token")
                return
            
            await manager.connect(websocket, connection_id, user_id)
            print(f"Sending auth_success to user {user_id} (connection_id: {connection_id})")
            await websocket.send_json({"type": "auth_success"})
            print(f"Auth success sent to user {user_id} (connection_id: {connection_id})")
        else:
            print(f"Invalid auth message type: {data.get('type')} from connection {connection_id}")
            await websocket.close(code=1008, reason="Authentication required")
            return
        
        # Handle signaling messages
        while True:
            data = await websocket.receive_json()
            message_type = data.get("type")
            
            if message_type == "call_offer":
                # Check if users are friends
                target_user_id = data.get("target_user_id")
                db = SessionLocal()
                try:
                    # Check if contact exists and is accepted
                    contact = db.query(Contact).filter(
                        ((Contact.user_id == user_id) & (Contact.contact_id == target_user_id)) |
                        ((Contact.user_id == target_user_id) & (Contact.contact_id == user_id)),
                        Contact.is_accepted == True
                    ).first()
                    
                    if not contact:
                        await websocket.send_json({
                            "type": "call_error",
                            "message": "You can only call accepted friends"
                        })
                        continue
                finally:
                    db.close()
                
                # Forward offer to target user
                print(f"Forwarding call_offer from user {user_id} to user {target_user_id}")
                print(f"Current connected users: {list(manager.user_connections.keys())}")
                success = await manager.send_to_user({
                    "type": "call_offer",
                    "from_user_id": user_id,
                    "offer": data.get("offer"),
                    "call_id": data.get("call_id")
                }, target_user_id)
                if not success:
                    # Send error back to caller
                    print(f"Failed to send call_offer to user {target_user_id} - user not connected")
                    await websocket.send_json({
                        "type": "call_error",
                        "message": f"Пользователь не в сети",
                        "call_id": data.get("call_id")
                    })
                else:
                    print(f"Call offer forwarded to user {target_user_id}")
            
            elif message_type == "call_answer":
                # Forward answer to caller
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "call_answer",
                    "from_user_id": user_id,
                    "answer": data.get("answer"),
                    "call_id": data.get("call_id")
                }, target_user_id)
            
            elif message_type == "ice_candidate":
                # Forward ICE candidate
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "ice_candidate",
                    "from_user_id": user_id,
                    "candidate": data.get("candidate"),
                    "call_id": data.get("call_id")
                }, target_user_id)
            
            elif message_type == "call_end":
                # Forward call end
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "call_end",
                    "from_user_id": user_id,
                    "call_id": data.get("call_id")
                }, target_user_id)
            
            elif message_type == "music_start":
                # Forward music start to other participant
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "music_start",
                    "from_user_id": user_id,
                    "music_url": data.get("music_url"),
                    "music_title": data.get("music_title"),
                    "music_thumbnail": data.get("music_thumbnail"),
                    "call_id": data.get("call_id"),
                    "start_time": data.get("start_time"),  # Timestamp when music started
                    "duration": data.get("duration"),  # Duration in milliseconds
                }, target_user_id)
            
            elif message_type == "music_stop":
                # Forward music stop to other participant
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "music_stop",
                    "from_user_id": user_id,
                    "call_id": data.get("call_id"),
                }, target_user_id)
            
            elif message_type == "music_pause":
                # Forward music pause/resume
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "music_pause",
                    "from_user_id": user_id,
                    "is_paused": data.get("is_paused"),
                    "position": data.get("position"),  # Current position in milliseconds
                    "timestamp": data.get("timestamp"),  # Server timestamp when message was sent
                    "call_id": data.get("call_id"),
                }, target_user_id)
            
            elif message_type == "music_sync":
                # Forward music position sync
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "music_sync",
                    "from_user_id": user_id,
                    "position": data.get("position"),  # Current position in milliseconds
                    "duration": data.get("duration"),  # Total duration in milliseconds
                    "timestamp": data.get("timestamp"),  # Client timestamp when position was captured
                    "is_playing": data.get("is_playing"),  # Is music currently playing
                    "call_id": data.get("call_id"),
                }, target_user_id)
            
            elif message_type == "music_seek":
                # Forward music seek to other participant
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "music_seek",
                    "from_user_id": user_id,
                    "call_id": data.get("call_id"),
                    "position": data.get("position"),
                    "timestamp": data.get("timestamp"),
                }, target_user_id)
            
            elif message_type == "call_rejected":
                # Forward call rejection
                target_user_id = data.get("target_user_id")
                await manager.send_to_user({
                    "type": "call_rejected",
                    "from_user_id": user_id,
                    "call_id": data.get("call_id")
                }, target_user_id)
    
    except WebSocketDisconnect:
        print(f"WebSocket disconnected: connection_id={connection_id}, user_id={user_id}")
        if user_id:
            manager.disconnect(connection_id, user_id)
    except Exception as e:
        print(f"WebSocket error: {e}")
        try:
            await websocket.close(code=1011, reason=str(e))
        except:
            pass
        if user_id:
            manager.disconnect(connection_id, user_id)

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8000)

