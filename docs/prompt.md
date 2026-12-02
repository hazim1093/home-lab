# Khutbah Notes App - React Native Expo Project

Build a mobile app using React Native Expo that records Friday sermons (Khutbah), transcribes them using AI, and creates formatted Islamic notes. Follow the UI/UX patterns from the Bible Note Taker app but with Islamic theming and color palette.

## UI Design Analysis & Requirements

Based on the Bible Note Taker screenshots, implement these design patterns:

### Main Screen (Notes List)
- **Clean Header**: App title "Khutbah Notes" with current date
- **Tab Navigation**: "All" and "Folder" tabs for organization
- **Note Cards**: Rounded cards showing:
  - Mosque microphone icon
  - Note title with truncation
  - Date and duration (e.g., "Jan 20, 2026 • 1min")
  - Two action buttons: "AI Summary" and "My Notes"
- **Empty State**: Inspirational Islamic message with mosque imagery
- **Bottom Navigation**: Simple layout with floating + button

### New Note Creation Modal
- **Slide-up Modal**: Similar to Bible Note's "New Note" modal
- **Single Option**: "Record Audio" with mosque microphone icon
- **Close Button**: X button at bottom to dismiss modal

### Recording Screen
- **Minimalist Design**: Clean, distraction-free interface
- **Large Record Button**: Prominent circular button (red when recording, gray when stopped)
- **Recording Status**:
  - "Recording..." text with pulsing animation
  - Timer showing current duration (MM:SS format)
- **Stop Button**: Clear way to end recording
- **Cancel Option**: Allow user to discard recording

### Processing Screen
- **Loading State**: "Processing your khutbah..." message
- **Progress Indicators**:
  - "Uploading audio..."
  - "Transcribing speech..."
  - "Generating notes..."
- **Sit Back Message**: "Sit back and relax while we work our magic ✨"

### Note Detail Screen
- **Audio Player**: Islamic-themed player with:
  - 5-second rewind/forward buttons
  - Play/pause with progress bar
  - Playback speed control (1.0x)
- **Action Buttons**:
  - **AI Summary** (with sparkle icon)
  - **Transcript +** (expandable transcription)
- **Content Sections**:
  - Main title (auto-generated)
  - Introduction and key points
  - Structured notes

### Welcome/Onboarding Screen
- **Beautiful Background**: Islamic architecture (mosque interior with light)
- **Welcome Message**: "Welcome to Khutbah Notes"
- **Subtitle**: Inspirational message about preserving Islamic knowledge
- **Get Started Button**: Prominent, rounded button

## Core Functionality

### Audio Recording
- Record Friday khutbahs/sermons with high quality
- Real-time waveform visualization during recording
- Automatic timestamping for note synchronization
- Background recording capability

### AI Processing Pipeline
- **Transcription**: Convert speech to text using configurable AI provider
- **Note Generation**: Create structured notes with Islamic context
- **Islamic Terminology**: AI should understand basic Islamic terms

### Note Structure Template
```
# [Auto-generated Title]

## Summary
[2-3 sentence overview]

## Key Points
- [Important point 1]
- [Important point 2]
- [Important point 3]

## Action Items
- [ ] [Actionable item 1]
- [ ] [Actionable item 2]

## Detailed Notes
[Organized content with proper formatting]
```

## Technical Requirements

### AI Integration (Configurable)
- Use configurable AI endpoints (OpenAI compatible)
- Whisper for transcription
- GPT-4 for note generation
- Custom prompts for Islamic context
- Make AI provider easily switchable

### Storage (Configurable)
- Local storage for offline access
- Configurable cloud storage options
- Audio file management
- Note data persistence

### Audio Handling
- Use Expo Audio for recording
- High-quality audio capture
- Proper audio session management
- File compression and storage

## User Experience Flow

1. **Main Screen**: User sees list of previous khutbah notes
2. **+ Button**: Taps floating action button
3. **Recording Modal**: Modal opens with "Record Audio" option
4. **Recording Screen**: Clean recording interface with timer
5. **Processing**: "Please wait while we process your khutbah..." message
6. **AI Generation**: Automatic transcription and note generation
7. **Note Review**: User can view AI summary and transcript
8. **Storage**: Notes saved locally and optionally to cloud

## File Structure Requirements
- Clean component architecture
- Separate services for AI, storage, and audio
- Configurable environment variables
- Proper error handling and loading states
- Offline capability

## Environment Configuration
Make these configurable through environment variables:
- AI service provider endpoints and API keys
- Storage provider configuration
- Audio quality settings

Build this as a focused, production-ready app that does one thing exceptionally well: recording khutbahs and converting them into useful, structured notes with beautiful Islamic-themed UI design.
