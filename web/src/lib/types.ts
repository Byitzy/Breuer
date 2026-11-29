export type Role = "admin" | "adult" | "child";

export interface Profile {
  id: string;
  display_name: string;
  avatar_path: string | null;
}

export interface Family {
  id: string;
  name: string;
  created_at: string;
}

export interface Membership {
  family_id: string;
  role: Role;
  families: Family;
}

export interface Member {
  user_id: string;
  role: Role;
  joined_at: string;
}

export interface Post {
  id: string;
  family_id: string;
  author_id: string;
  body: string;
  image_path: string | null;
  created_at: string;
}

export interface FamilyEvent {
  id: string;
  family_id: string;
  title: string;
  description: string;
  location: string;
  starts_at: string;
  ends_at: string | null;
  all_day: boolean;
  created_by: string | null;
}

export interface Invite {
  code: string;
  family_id: string;
  role: Role;
  expires_at: string;
}

export const canCreateEvents = (role: Role | undefined) => role === "admin" || role === "adult";
export const isAdmin = (role: Role | undefined) => role === "admin";
