/**
 * Apps connected through Composio with no app-specific code: each entry names the Composio toolkit
 * and the handful of its tools Naiwa offers. Tool schemas come from composioTools.generated.ts
 * (run `npm run sync:composio` after editing this list); whether a tool writes comes from
 * Composio's readOnlyHint, and writes go through the approval card like every other write.
 *
 * Keep each list short (4–8): every connected app's tools go into the task worker's context, and
 * Composio's own "important" sets run to 40–50 tools per app.
 *
 * No imports here: scripts/sync-composio-tools.mts loads this file directly with Node.
 */

export type AppCategory = 'files' | 'docs' | 'tasks' | 'chat' | 'dev' | 'meetings' | 'notes';

export interface ComposioAppTool {
  slug: string;
  /** Write tools only: never offer "always allow" (messages others read; injection could exfiltrate). */
  neverAlways?: boolean;
  /** Top-level parameters to hide from the model (rarely useful, or that bloat the schema). */
  omit?: string[];
  /** Keep only these top-level parameters (for tools with dozens of rarely used options). */
  keep?: string[];
}

export interface ComposioApp {
  /** Connector kind, stored in connectors.kind and used by the app. */
  kind: string;
  /** Composio toolkit slug. */
  toolkit: string;
  /** Display name. */
  name: string;
  /** One line for the Connectors list and the suggestion card. */
  blurb: string;
  blurbEn: string;
  category: AppCategory;
  /** When the model should reach for this app; also used to pick it for a suggestion. */
  useFor: string;
  tools: ComposioAppTool[];
}

/** A tool's schema as snapshotted by scripts/sync-composio-tools.mts. */
export interface ComposioToolSnapshot {
  toolkit: string;
  /** Toolkit version the schema came from; tool calls pin it so schema and execution match. */
  version: string;
  description: string;
  readOnly: boolean;
  parameters: Record<string, unknown>;
}

export const COMPOSIO_APPS: ComposioApp[] = [
  {
    kind: 'google_drive',
    toolkit: 'googledrive',
    name: 'Google Drive',
    blurb: '找文件、读取文档内容、新建文件夹和文本文件',
    blurbEn: 'Find files, read documents, create folders and text files',
    category: 'files',
    useFor: 'finding files in Google Drive and reading Google Docs/Sheets/Slides content as text',
    tools: [
      { slug: 'GOOGLEDRIVE_FIND_FILE' },
      { slug: 'GOOGLEDRIVE_GET_FILE_METADATA' },
      { slug: 'GOOGLEDRIVE_EXPORT_GOOGLE_WORKSPACE_FILE' },
      { slug: 'GOOGLEDRIVE_CREATE_FILE_FROM_TEXT' },
      { slug: 'GOOGLEDRIVE_CREATE_FOLDER' },
    ],
  },
  {
    kind: 'google_docs',
    toolkit: 'googledocs',
    name: 'Google Docs',
    blurb: '搜索和阅读文档，新建文档、往文档里写内容',
    blurbEn: 'Search and read documents, create and add to them',
    category: 'docs',
    useFor: 'reading, creating and adding to Google Docs',
    tools: [
      { slug: 'GOOGLEDOCS_SEARCH_DOCUMENTS' },
      { slug: 'GOOGLEDOCS_GET_DOCUMENT_PLAINTEXT' },
      { slug: 'GOOGLEDOCS_CREATE_DOCUMENT_MARKDOWN' },
      { slug: 'GOOGLEDOCS_INSERT_TEXT_ACTION' },
    ],
  },
  {
    kind: 'google_sheets',
    toolkit: 'googlesheets',
    name: 'Google Sheets',
    blurb: '读表格、追加一行记录、更新单元格',
    blurbEn: 'Read sheets, add rows, update cells',
    category: 'docs',
    useFor: 'reading spreadsheets and logging rows (expenses, habits, lists) in Google Sheets',
    tools: [
      { slug: 'GOOGLESHEETS_SEARCH_SPREADSHEETS' },
      { slug: 'GOOGLESHEETS_GET_SHEET_NAMES' },
      { slug: 'GOOGLESHEETS_BATCH_GET' },
      { slug: 'GOOGLESHEETS_SPREADSHEETS_VALUES_APPEND' },
      { slug: 'GOOGLESHEETS_VALUES_UPDATE' },
      { slug: 'GOOGLESHEETS_CREATE_GOOGLE_SHEET1' },
    ],
  },
  {
    kind: 'google_tasks',
    toolkit: 'googletasks',
    name: 'Google Tasks',
    blurb: '查看待办、添加待办、标记完成',
    blurbEn: 'See, add and check off to-dos',
    category: 'tasks',
    useFor: "the user's to-do list in Google Tasks",
    tools: [
      { slug: 'GOOGLETASKS_LIST_TASK_LISTS' },
      { slug: 'GOOGLETASKS_LIST_ALL_TASKS' },
      { slug: 'GOOGLETASKS_INSERT_TASK' },
      { slug: 'GOOGLETASKS_PATCH_TASK' },
    ],
  },
  {
    kind: 'microsoft_todo',
    toolkit: 'microsoft_todo',
    name: 'Microsoft To Do',
    blurb: '查看待办、添加待办、标记完成',
    blurbEn: 'See, add and check off to-dos',
    category: 'tasks',
    useFor: "the user's to-do list in Microsoft To Do",
    tools: [
      { slug: 'MICROSOFT_TODO_LIST_TASK_LISTS' },
      { slug: 'MICROSOFT_TODO_LIST_TASKS' },
      { slug: 'MICROSOFT_TODO_CREATE_TASK' },
      { slug: 'MICROSOFT_TODO_UPDATE_TASK' },
      { slug: 'MICROSOFT_TODO_COMPLETE_TASK' },
    ],
  },
  {
    kind: 'todoist',
    toolkit: 'todoist',
    name: 'Todoist',
    blurb: '查看今天和逾期的任务、添加任务、标记完成',
    blurbEn: "See today's and overdue tasks, add tasks, check them off",
    category: 'tasks',
    useFor: "the user's tasks in Todoist (today, overdue, by project)",
    tools: [
      { slug: 'TODOIST_FILTER_TASKS' },
      { slug: 'TODOIST_GET_ALL_PROJECTS' },
      { slug: 'TODOIST_CREATE_TASK' },
      { slug: 'TODOIST_UPDATE_TASK' },
      { slug: 'TODOIST_CLOSE_TASK_V1' },
    ],
  },
  {
    kind: 'ticktick',
    toolkit: 'ticktick',
    name: 'TickTick',
    blurb: '滴答清单国际版：查看和添加任务、标记完成',
    blurbEn: 'See, add and check off tasks',
    category: 'tasks',
    useFor: "the user's tasks in TickTick (滴答清单, international accounts)",
    tools: [
      { slug: 'TICKTICK_LIST_UNDONE_TASKS' },
      { slug: 'TICKTICK_SEARCH_TASKS' },
      { slug: 'TICKTICK_GET_USER_PROJECT' },
      { slug: 'TICKTICK_CREATE_TASK' },
      { slug: 'TICKTICK_UPDATE_TASK' },
      { slug: 'TICKTICK_COMPLETE_TASK' },
    ],
  },
  {
    kind: 'onedrive',
    toolkit: 'one_drive',
    name: 'OneDrive',
    blurb: '搜索和浏览文件、新建文本文件',
    blurbEn: 'Search and browse files, create text files',
    category: 'files',
    useFor: 'finding files in OneDrive',
    tools: [
      { slug: 'ONE_DRIVE_SEARCH_ITEMS' },
      { slug: 'ONE_DRIVE_ONEDRIVE_LIST_ITEMS' },
      { slug: 'ONE_DRIVE_GET_ITEM' },
      { slug: 'ONE_DRIVE_ONEDRIVE_CREATE_TEXT_FILE' },
    ],
  },
  {
    kind: 'dropbox',
    toolkit: 'dropbox',
    name: 'Dropbox',
    blurb: '搜索文件、读取文本文件、新建文件夹',
    blurbEn: 'Search files, read text files, create folders',
    category: 'files',
    useFor: 'finding and reading files in Dropbox',
    tools: [
      { slug: 'DROPBOX_SEARCH_FILE_OR_FOLDER' },
      { slug: 'DROPBOX_LIST_FILES_IN_FOLDER' },
      { slug: 'DROPBOX_READ_FILE' },
      { slug: 'DROPBOX_CREATE_FOLDER' },
    ],
  },
  {
    kind: 'onenote',
    toolkit: 'onenote',
    name: 'OneNote',
    blurb: '浏览笔记本、读取页面、新建笔记',
    blurbEn: 'Browse notebooks, read pages, create notes',
    category: 'notes',
    useFor: "the user's OneNote notebooks and pages",
    tools: [
      { slug: 'ONENOTE_LIST_USER_NOTEBOOKS' },
      { slug: 'ONENOTE_LIST_USER_SECTIONS' },
      { slug: 'ONENOTE_LIST_USER_PAGES' },
      { slug: 'ONENOTE_GET_ONENOTE_USER_PAGE_CONTENT' },
      { slug: 'ONENOTE_CREATE_ME_SECTIONS_PAGES' },
    ],
  },
  {
    kind: 'slack',
    toolkit: 'slack',
    name: 'Slack',
    blurb: '搜索消息、看频道和讨论串、帮你发消息',
    blurbEn: 'Search messages, read channels and threads, send messages for you',
    category: 'chat',
    useFor: "searching and reading the user's Slack messages and sending Slack messages",
    tools: [
      { slug: 'SLACK_SEARCH_MESSAGES' },
      { slug: 'SLACK_FIND_CHANNELS' },
      { slug: 'SLACK_FIND_USERS' },
      { slug: 'SLACK_FETCH_CONVERSATION_HISTORY' },
      { slug: 'SLACK_FETCH_MESSAGE_THREAD_FROM_A_CONVERSATION' },
      { slug: 'SLACK_SEND_MESSAGE', neverAlways: true, omit: ['blocks', 'fallback_text'] },
      { slug: 'SLACK_CREATE_A_REMINDER' },
    ],
  },
  {
    kind: 'github',
    toolkit: 'github',
    name: 'GitHub',
    blurb: '查看通知、Issue 和 PR，帮你开 Issue、写评论',
    blurbEn: 'See notifications, issues and PRs, open issues, write comments',
    category: 'dev',
    useFor: "the user's GitHub notifications, issues, pull requests and repositories",
    tools: [
      { slug: 'GITHUB_LIST_NOTIFICATIONS' },
      { slug: 'GITHUB_SEARCH_ISSUES_AND_PULL_REQUESTS' },
      { slug: 'GITHUB_GET_AN_ISSUE' },
      { slug: 'GITHUB_GET_A_PULL_REQUEST' },
      { slug: 'GITHUB_LIST_REPOSITORIES_FOR_THE_AUTHENTICATED_USER' },
      { slug: 'GITHUB_GET_REPOSITORY_CONTENT' },
      { slug: 'GITHUB_CREATE_AN_ISSUE' },
      { slug: 'GITHUB_CREATE_AN_ISSUE_COMMENT', neverAlways: true },
    ],
  },
  {
    kind: 'linear',
    toolkit: 'linear',
    name: 'Linear',
    blurb: '查看和搜索 Issue，帮你建 Issue、更新状态、写评论',
    blurbEn: 'See and search issues, create and update them, write comments',
    category: 'dev',
    useFor: 'issues and projects in Linear',
    tools: [
      { slug: 'LINEAR_SEARCH_ISSUES' },
      { slug: 'LINEAR_LIST_LINEAR_ISSUES' },
      { slug: 'LINEAR_GET_LINEAR_ISSUE' },
      { slug: 'LINEAR_LIST_LINEAR_TEAMS' },
      { slug: 'LINEAR_CREATE_LINEAR_ISSUE' },
      { slug: 'LINEAR_UPDATE_ISSUE' },
      { slug: 'LINEAR_CREATE_LINEAR_COMMENT', neverAlways: true },
    ],
  },
  {
    kind: 'zoom',
    toolkit: 'zoom',
    name: 'Zoom',
    blurb: '查看会议、读取会议纪要和转写、创建会议',
    blurbEn: 'See meetings, read their notes and transcripts, create meetings',
    category: 'meetings',
    useFor: "the user's Zoom meetings, meeting summaries and transcripts, and scheduling Zoom meetings",
    tools: [
      { slug: 'ZOOM_LIST_MEETINGS' },
      { slug: 'ZOOM_GET_A_MEETING' },
      { slug: 'ZOOM_GET_A_MEETING_SUMMARY' },
      { slug: 'ZOOM_GET_MEETING_TRANSCRIPT' },
      {
        slug: 'ZOOM_CREATE_A_MEETING',
        keep: ['topic', 'agenda', 'type', 'start_time', 'duration', 'timezone', 'user_id', 'password', 'settings__meeting__invitees', 'settings__waiting__room', 'settings__join__before__host'],
      },
    ],
  },
  {
    kind: 'google_meet',
    toolkit: 'googlemeet',
    name: 'Google Meet',
    blurb: '创建会议链接、读取会议转写',
    blurbEn: 'Create meeting links, read meeting transcripts',
    category: 'meetings',
    useFor: 'creating Google Meet links and reading past Google Meet transcripts',
    tools: [
      { slug: 'GOOGLEMEET_CREATE_MEET' },
      { slug: 'GOOGLEMEET_LIST_CONFERENCE_RECORDS' },
      { slug: 'GOOGLEMEET_GET_TRANSCRIPTS_BY_CONFERENCE_RECORD_ID' },
      { slug: 'GOOGLEMEET_LIST_TRANSCRIPT_ENTRIES' },
    ],
  },
];

export const COMPOSIO_APP_BY_KIND: Record<string, ComposioApp> = Object.fromEntries(COMPOSIO_APPS.map((a) => [a.kind, a]));

export function isComposioApp(kind: string): boolean {
  return kind in COMPOSIO_APP_BY_KIND;
}
