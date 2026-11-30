package center.breuer.app.e2ee

import android.content.Context
import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.builtins.ListSerializer

/**
 * Decrypted chat messages, chat titles and what the person has read, on this
 * phone only (a device decrypts each MLS message once). One database per
 * signed-in person, in the app's private storage.
 */
@Entity(tableName = "chat_messages", indices = [Index(value = ["groupId", "messageId"])])
data class ChatMessageEntity(
    @PrimaryKey val messageId: Long,
    val groupId: String,
    val senderUser: String,
    val senderDevice: String,
    val chatMessageId: String,
    val body: String,
    val sentAt: String,
    val replyTo: String?,
    /** JSON list of [AttachmentPayload]. */
    val attachments: String,
)

@Entity(tableName = "chat_titles")
data class ChatTitleEntity(
    @PrimaryKey val groupId: String,
    val title: String,
    val messageId: Long,
    /** Who set the title (kept for the encrypted backup); empty for titles stored before version 2. */
    @ColumnInfo(defaultValue = "") val senderUser: String = "",
    @ColumnInfo(defaultValue = "") val senderDevice: String = "",
)

@Entity(tableName = "chat_read")
data class ChatReadEntity(@PrimaryKey val groupId: String, val lastReadMessageId: Long)

data class UnreadCount(
    @ColumnInfo(name = "groupId") val groupId: String,
    @ColumnInfo(name = "unread") val unread: Int,
)

private val attachmentList = ListSerializer(AttachmentPayload.serializer())

fun ChatMessageEntity.toStored() = StoredChatMessage(
    groupId = groupId,
    messageId = messageId,
    senderUser = senderUser,
    senderDevice = senderDevice,
    payload = ChatPayload(
        id = chatMessageId,
        body = body,
        attachments = E2eeJson.decodeFromString(attachmentList, attachments),
        replyTo = replyTo,
        sentAt = sentAt,
    ),
)

fun StoredChatMessage.toEntity() = ChatMessageEntity(
    messageId = messageId,
    groupId = groupId,
    senderUser = senderUser,
    senderDevice = senderDevice,
    chatMessageId = payload.id,
    body = payload.body,
    sentAt = payload.sentAt,
    replyTo = payload.replyTo,
    attachments = E2eeJson.encodeToString(attachmentList, payload.attachments),
)

@Dao
interface ChatDao {
    @Upsert
    suspend fun upsert(message: ChatMessageEntity)

    @Query("DELETE FROM chat_messages WHERE groupId = :groupId AND messageId IN (:ids)")
    suspend fun delete(groupId: String, ids: List<Long>)

    @Query("SELECT messageId FROM chat_messages WHERE groupId = :groupId ORDER BY messageId DESC LIMIT :limit")
    suspend fun recentIds(groupId: String, limit: Int): List<Long>

    @Query("DELETE FROM chat_messages WHERE groupId = :groupId")
    suspend fun deleteGroupMessages(groupId: String)

    @Query("DELETE FROM chat_titles WHERE groupId = :groupId")
    suspend fun deleteTitle(groupId: String)

    @Query("DELETE FROM chat_read WHERE groupId = :groupId")
    suspend fun deleteRead(groupId: String)

    @Query("SELECT * FROM chat_titles WHERE groupId = :groupId")
    suspend fun title(groupId: String): ChatTitleEntity?

    @Upsert
    suspend fun upsertTitle(title: ChatTitleEntity)

    @Query("SELECT * FROM chat_titles")
    fun observeTitles(): Flow<List<ChatTitleEntity>>

    @Query("SELECT * FROM chat_titles ORDER BY messageId")
    suspend fun allTitles(): List<ChatTitleEntity>

    @Query("SELECT * FROM chat_messages ORDER BY messageId")
    suspend fun allMessages(): List<ChatMessageEntity>

    /** Newest first, the first [limit] messages. */
    @Query("SELECT * FROM chat_messages WHERE groupId = :groupId ORDER BY messageId DESC LIMIT :limit")
    fun observe(groupId: String, limit: Int): Flow<List<ChatMessageEntity>>

    /** The newest message of every chat. */
    @Query("SELECT * FROM chat_messages WHERE messageId IN (SELECT MAX(messageId) FROM chat_messages GROUP BY groupId)")
    fun observeLast(): Flow<List<ChatMessageEntity>>

    @Query(
        "SELECT m.groupId AS groupId, COUNT(*) AS unread FROM chat_messages m " +
            "LEFT JOIN chat_read r ON r.groupId = m.groupId " +
            "WHERE m.senderUser != :me AND m.messageId > COALESCE(r.lastReadMessageId, 0) GROUP BY m.groupId",
    )
    fun observeUnread(me: String): Flow<List<UnreadCount>>

    @Query("SELECT * FROM chat_read WHERE groupId = :groupId")
    suspend fun read(groupId: String): ChatReadEntity?

    @Upsert
    suspend fun upsertRead(read: ChatReadEntity)
}

@Database(
    entities = [ChatMessageEntity::class, ChatTitleEntity::class, ChatReadEntity::class],
    version = 2,
    exportSchema = false,
)
abstract class ChatDatabase : RoomDatabase() {
    abstract fun chats(): ChatDao

    companion object {
        /** Version 2: chat titles remember who set them (the backup carries the sender). */
        private val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE chat_titles ADD COLUMN senderUser TEXT NOT NULL DEFAULT ''")
                db.execSQL("ALTER TABLE chat_titles ADD COLUMN senderDevice TEXT NOT NULL DEFAULT ''")
            }
        }

        fun open(context: Context, userId: String): ChatDatabase =
            Room.databaseBuilder(context, ChatDatabase::class.java, "chats-$userId.db")
                .addMigrations(MIGRATION_1_2)
                .build()
    }
}

class RoomChatStore(private val dao: ChatDao) : ChatStore {
    private val titleLock = Mutex()

    override suspend fun upsertMessage(message: StoredChatMessage) = dao.upsert(message.toEntity())

    override suspend fun deleteMessages(groupId: String, messageIds: Collection<Long>) {
        messageIds.chunked(500).forEach { dao.delete(groupId, it) }
    }

    override suspend fun setTitle(title: StoredChatTitle) = titleLock.withLock {
        val old = dao.title(title.groupId)
        if (old == null || old.messageId <= title.messageId) {
            dao.upsertTitle(ChatTitleEntity(title.groupId, title.title, title.messageId, title.senderUser, title.senderDevice))
        }
    }

    override suspend fun title(groupId: String): String? = dao.title(groupId)?.title

    override suspend fun allMessages(): List<StoredChatMessage> = dao.allMessages().map { it.toStored() }

    override suspend fun allTitles(): List<StoredChatTitle> =
        dao.allTitles().map { StoredChatTitle(it.groupId, it.messageId, it.title, it.senderUser, it.senderDevice) }

    override suspend fun recentIds(groupId: String, limit: Int) = dao.recentIds(groupId, limit)

    override suspend fun forget(groupId: String) {
        dao.deleteGroupMessages(groupId)
        dao.deleteTitle(groupId)
        dao.deleteRead(groupId)
    }

    override suspend fun markRead(groupId: String, messageId: Long) {
        val old = dao.read(groupId)?.lastReadMessageId ?: 0L
        if (messageId > old) dao.upsertRead(ChatReadEntity(groupId, messageId))
    }
}
