package com.studyos.reader

import android.app.Application
import com.studyos.reader.data.GoogleDriveAuthManager
import com.studyos.reader.data.GoogleDriveSyncRepository
import com.studyos.reader.data.LocalLibraryStore
import com.studyos.reader.data.ReadingPreferences
import com.studyos.reader.data.StudyQueueClient

class StudyOSReaderApp : Application() {
    lateinit var preferences: ReadingPreferences
        private set
    lateinit var libraryStore: LocalLibraryStore
        private set
    lateinit var authManager: GoogleDriveAuthManager
        private set
    lateinit var driveSyncRepository: GoogleDriveSyncRepository
        private set
    lateinit var queueClient: StudyQueueClient
        private set

    override fun onCreate() {
        super.onCreate()
        preferences = ReadingPreferences(applicationContext)
        libraryStore = LocalLibraryStore(applicationContext)
        authManager = GoogleDriveAuthManager(
            context = applicationContext,
            preferences = preferences
        )
        driveSyncRepository = GoogleDriveSyncRepository(
            context = applicationContext,
            libraryStore = libraryStore,
            preferences = preferences,
            authManager = authManager
        )
        queueClient = StudyQueueClient(
            context = applicationContext,
            preferences = preferences
        )
    }
}
