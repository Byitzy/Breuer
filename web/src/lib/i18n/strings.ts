// UI strings for every supported language. The English table defines the keys;
// every other language must provide every key (enforced by the type below).

export const LOCALES = ["en", "yi"] as const;
export type Locale = (typeof LOCALES)[number];

export const LOCALE_NAMES: Record<Locale, string> = { en: "English", yi: "אידיש" };
export const RTL: Record<Locale, boolean> = { en: false, yi: true };

const en = {
  app_name: "Breuer",
  app_tagline: "Our family, in one place.",
  loading: "Loading",
  generic_error: "Something went wrong. Please try again.",
  family_member: "Family member",

  // Sign in
  email: "Email",
  send_code: "Send me a code",
  sending: "Sending…",
  code_sent: "We emailed a 6-digit code to {email}.",
  code: "Code",
  sign_in: "Sign in",
  checking: "Checking…",
  different_email: "Use a different email",

  // Onboarding
  welcome: "Welcome!",
  welcome_sub: "Tell us your name, then start a family or join one.",
  your_name: "Your name",
  your_name_ph: "e.g. Chaya Breuer",
  join_title: "Join with a code",
  join_sub: "Someone in the family can send you an 8-letter invite code.",
  invite_code: "Invite code",
  join_family: "Join family",
  joining: "Joining…",
  new_family_title: "Start a new family",
  family_name: "Family name",
  family_name_ph: "e.g. The Breuers",
  create_family: "Create family",
  creating: "Creating…",
  back: "Back",
  sign_out: "Sign out",

  // Navigation
  tab_feed: "Feed",
  tab_calendar: "Calendar",
  tab_family: "Family",
  switch_family: "Switch family",
  add_family_option: "+ Add another family…",

  // Feed
  write_post: "Write a post",
  post_ph: "Share something with the family…",
  photo: "Photo",
  remove: "Remove",
  selected_photo: "Selected photo",
  post: "Post",
  posting: "Posting…",
  no_posts: "No posts yet. Share the first one!",
  delete: "Delete",
  confirm_delete_post: "Delete this post?",
  older_posts: "Show older posts",
  just_now: "just now",
  minutes_ago: "{n} min ago",
  hours_ago: "{n} h ago",
  yesterday: "Yesterday",

  // Calendar
  coming_up: "Coming up",
  new_event: "New event",
  nothing_on_calendar: "Nothing on the calendar yet.",
  confirm_delete_event: "Delete “{title}”?",
  all_day: "All day",
  event_what: "What",
  event_title_ph: "e.g. Chanukah party at Bubby’s",
  event_starts: "Starts",
  event_ends: "Ends (optional)",
  event_where: "Where (optional)",
  event_details: "Details (optional)",
  end_before_start: "The end must be after the start.",
  cancel: "Cancel",
  save_event: "Save event",
  saving: "Saving…",

  // Family
  members: "Members",
  you_suffix: "(you)",
  role_admin: "Admin",
  role_adult: "Adult",
  role_child: "Child",
  invite_someone: "Invite someone",
  invite_as: "Invite as",
  create_code: "Create code",
  invite_details: "For: {role} · expires {date}",
  share_code: "Share code",
  copied: "Copied!",
  share_text: "Join our family on Breuer! Sign in and enter this code: {code}",
  my_profile: "My profile",
  display_name: "Display name",
  save: "Save",
  signed_in_as: "Signed in as ",
  join_another: "Join or start another family",
  leave_family: "Leave this family",
  confirm_leave: "Leave {family}? You’ll need a new invite code to rejoin.",
  language: "Language",
};

export type StringKey = keyof typeof en;

const yi: Record<StringKey, string> = {
  app_name: "ברויער",
  app_tagline: "אונזער משפחה, אויף איין ארט.",
  loading: "לאדנט",
  generic_error: "עפעס איז נישט געלונגען. פרובירט נאכאמאל.",
  family_member: "משפחה מיטגליד",

  email: "אימעיל",
  send_code: "שיקט מיר א קאוד",
  sending: "שיקט…",
  code_sent: "מיר האבן געשיקט א 6־ציפער קאוד צו {email}.",
  code: "קאוד",
  sign_in: "אריינגיין",
  checking: "קוקט איבער…",
  different_email: "ניצן אן אנדער אימעיל",

  welcome: "ברוכים הבאים!",
  welcome_sub: "שרייבט אריין אייער נאמען, און דערנאך עפנט א משפחה אדער שליסט זיך אן צו איינע.",
  your_name: "אייער נאמען",
  your_name_ph: "למשל: חיה ברויער",
  join_title: "אנשליסן זיך מיט א קאוד",
  join_sub: "עמעצער אין דער משפחה קען אייך שיקן אן איינלאדונג־קאוד פון 8 אותיות.",
  invite_code: "איינלאדונג־קאוד",
  join_family: "אנשליסן זיך",
  joining: "שליסט זיך אן…",
  new_family_title: "עפענען א נייע משפחה",
  family_name: "משפחה נאמען",
  family_name_ph: "למשל: משפחת ברויער",
  create_family: "עפענען משפחה",
  creating: "עפנט…",
  back: "צוריק",
  sign_out: "ארויסגיין",

  tab_feed: "נייעס",
  tab_calendar: "קאלענדאר",
  tab_family: "משפחה",
  switch_family: "טוישן משפחה",
  add_family_option: "+ צולייגן נאך א משפחה…",

  write_post: "שרייבן א פאסט",
  post_ph: "טיילט עפעס מיט דער משפחה…",
  photo: "בילד",
  remove: "אראפנעמען",
  selected_photo: "אויסגעקליבענע בילד",
  post: "שיקן",
  posting: "שיקט…",
  no_posts: "נאך קיין פאסטס נישטא. זייט דער ערשטער!",
  delete: "אויסמעקן",
  confirm_delete_post: "אויסמעקן דעם פאסט?",
  older_posts: "ווייזן עלטערע פאסטס",
  just_now: "יעצט",
  minutes_ago: "פאר {n} מינוט",
  hours_ago: "פאר {n} שעה",
  yesterday: "נעכטן",

  coming_up: "וואס קומט",
  new_event: "נייע געשעעניש",
  nothing_on_calendar: "נאך גארנישט אויפן קאלענדאר.",
  confirm_delete_event: "אויסמעקן „{title}“?",
  all_day: "גאנצן טאג",
  event_what: "וואס",
  event_title_ph: "למשל: חנוכה מסיבה ביי באבי",
  event_starts: "הייבט אן",
  event_ends: "ענדיגט זיך (נישט נויטיג)",
  event_where: "וואו (נישט נויטיג)",
  event_details: "פרטים (נישט נויטיג)",
  end_before_start: "דער סוף מוז זיין נאכן אנהייב.",
  cancel: "באטל מאכן",
  save_event: "היטן",
  saving: "היט…",

  members: "מיטגלידער",
  you_suffix: "(איר)",
  role_admin: "פארוואלטער",
  role_adult: "דערוואקסענער",
  role_child: "קינד",
  invite_someone: "איינלאדן עמעצן",
  invite_as: "איינלאדן אלס",
  create_code: "מאכן א קאוד",
  invite_details: "פאר: {role} · גילטיג ביז {date}",
  share_code: "טיילן דעם קאוד",
  copied: "קאפירט!",
  share_text: "שליסט אייך אן צו אונזער משפחה אויף ברויער! גייט אריין און שרייבט אריין דעם קאוד: {code}",
  my_profile: "מיין פראפיל",
  display_name: "נאמען",
  save: "היטן",
  signed_in_as: "אריינגעגאנגען אלס ",
  join_another: "אנשליסן זיך אדער עפענען נאך א משפחה",
  leave_family: "פארלאזן די משפחה",
  confirm_leave: "פארלאזן {family}? איר וועט דארפן א נייעם קאוד כדי זיך צוריק אנצושליסן.",
  language: "שפראך",
};

export const STRINGS: Record<Locale, Record<StringKey, string>> = { en, yi };

export function format(template: string, vars?: Record<string, string | number>): string {
  if (!vars) return template;
  return template.replace(/\{(\w+)\}/g, (m, k) => (k in vars ? String(vars[k]) : m));
}
