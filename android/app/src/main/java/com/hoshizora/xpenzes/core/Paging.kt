package com.hoshizora.xpenzes.core

/** The server returns at most this many rows per request (Supabase's default). */
const val SERVER_PAGE_SIZE = 1000

/**
 * Every row of a query: asks for the next page until one comes back short. [page] gets the first and last
 * row number (inclusive) and must use an order with a unique last column, or rows can repeat or go missing.
 */
suspend fun <T> allRows(pageSize: Int = SERVER_PAGE_SIZE, page: suspend (from: Long, to: Long) -> List<T>): List<T> {
    val rows = mutableListOf<T>()
    while (true) {
        val next = page(rows.size.toLong(), rows.size.toLong() + pageSize - 1)
        rows += next
        if (next.size < pageSize) return rows
    }
}
