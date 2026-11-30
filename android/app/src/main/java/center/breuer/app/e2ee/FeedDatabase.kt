package center.breuer.app.e2ee

import android.content.Context
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.builtins.ListSerializer

/**
 * Decrypted posts on this phone. A device can decrypt each MLS message only
 * once, so this is where the readable post lives (and in the encrypted
 * backup). One database per signed-in person, in the app's private storage.
 */
@Entity(tableName = "posts", indices = [Index(value = ["groupId", "messageId"])])
data class PostEntity(
    @PrimaryKey val messageId: Long,
    val groupId: String,
    val senderUser: String,
    val senderDevice: String,
    val postId: String,
    val body: String,
    val sentAt: String,
    /** JSON list of [AttachmentPayload]. */
    val attachments: String,
)

private val attachmentList = ListSerializer(AttachmentPayload.serializer())

fun PostEntity.toStored() = StoredPost(
    groupId = groupId,
    messageId = messageId,
    senderUser = senderUser,
    senderDevice = senderDevice,
    payload = PostPayload(
        id = postId,
        body = body,
        attachments = E2eeJson.decodeFromString(attachmentList, attachments),
        sentAt = sentAt,
    ),
)

fun StoredPost.toEntity() = PostEntity(
    messageId = messageId,
    groupId = groupId,
    senderUser = senderUser,
    senderDevice = senderDevice,
    postId = payload.id,
    body = payload.body,
    sentAt = payload.sentAt,
    attachments = E2eeJson.encodeToString(attachmentList, payload.attachments),
)

@Dao
interface PostDao {
    @Upsert
    suspend fun upsert(post: PostEntity)

    @Query("DELETE FROM posts WHERE groupId = :groupId AND messageId IN (:ids)")
    suspend fun delete(groupId: String, ids: List<Long>)

    @Query("SELECT messageId FROM posts WHERE groupId = :groupId ORDER BY messageId DESC LIMIT :limit")
    suspend fun recentIds(groupId: String, limit: Int): List<Long>

    @Query("SELECT * FROM posts")
    suspend fun all(): List<PostEntity>

    /** Newest first (server order), the first [limit] posts. */
    @Query("SELECT * FROM posts WHERE groupId = :groupId ORDER BY messageId DESC LIMIT :limit")
    fun observe(groupId: String, limit: Int): Flow<List<PostEntity>>

    @Query("SELECT COUNT(*) FROM posts WHERE groupId = :groupId")
    fun count(groupId: String): Flow<Int>
}

@Database(entities = [PostEntity::class], version = 1, exportSchema = false)
abstract class FeedDatabase : RoomDatabase() {
    abstract fun posts(): PostDao

    companion object {
        fun open(context: Context, userId: String): FeedDatabase =
            Room.databaseBuilder(context, FeedDatabase::class.java, "feed-$userId.db").build()
    }
}

class RoomFeedStore(private val dao: PostDao) : FeedStore {
    override suspend fun upsert(post: StoredPost) = dao.upsert(post.toEntity())

    override suspend fun delete(groupId: String, messageIds: Collection<Long>) {
        messageIds.chunked(500).forEach { dao.delete(groupId, it) }
    }

    override suspend fun recentIds(groupId: String, limit: Int) = dao.recentIds(groupId, limit)

    override suspend fun all() = dao.all().map { it.toStored() }
}
