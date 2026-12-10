/**
 * vim: set ts=4 :
 * =============================================================================
 * SourceMod Basecommands Plugin
 * Provides kick functionality
 *
 * SourceMod (C)2004-2008 AlliedModders LLC.  All rights reserved.
 * Modified for CS:S v34 servers (v34_server_base, extras/basecommands):
 *   the admin-menu kick asks for a reason (list from configs/kick_reasons.txt,
 *   built-in Russian list if the file is missing). Same functions as stock kick.sp,
 *   so basecommands.sp of SM 1.7 ... 1.13 compiles with it unchanged.
 * =============================================================================
 *
 * This program is free software; you can redistribute it and/or modify it under
 * the terms of the GNU General Public License, version 3.0, as published by the
 * Free Software Foundation.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
 * FOR A PARTICULAR PURPOSE.  See the GNU General Public License for more
 * details.
 *
 * You should have received a copy of the GNU General Public License along with
 * this program.  If not, see <http://www.gnu.org/licenses/>.
 *
 * As a special exception, AlliedModders LLC gives you permission to link the
 * code of this program (as well as its derivative works) to "Half-Life 2," the
 * "Source Engine," the "SourcePawn JIT," and any Game MODs that run on software
 * by the Valve Corporation.  You must obey the GNU General Public License in
 * all respects for all other code used.  Additionally, AlliedModders LLC grants
 * this exception to all derivative works.  AlliedModders LLC defines further
 * exceptions, found in LICENSE.txt (as of this writing, version JULY-31-2007),
 * or <http://www.sourcemod.net/license.php>.
 */

int g_iKickTarget[MAXPLAYERS + 1];	// userid chosen in the target menu

void PerformKick(int client, int target, const char[] reason)
{
	LogAction(client, target, "\"%L\" kicked \"%L\" (reason \"%s\")", client, target, reason);

	if (reason[0] == '\0')
	{
		KickClient(target, "%t", "Kicked by admin");
	}
	else
	{
		KickClient(target, "%s", reason);
	}
}

void DisplayKickMenu(int client)
{
	Menu menu = new Menu(MenuHandler_Kick);

	char title[100];
	Format(title, sizeof(title), "%T:", "Kick player", client);
	menu.SetTitle(title);
	menu.ExitBackButton = CheckCommandAccess(client, "sm_admin", ADMFLAG_GENERIC, false);

	AddTargetsToMenu(menu, client, false, false);

	menu.Display(client, MENU_TIME_FOREVER);
}

// configs/kick_reasons.txt: one reason per line; "//" lines and empty lines are skipped.
// A line "text|shown" kicks with "text" and shows "shown" in the menu.
void DisplayKickReasonMenu(int client)
{
	Menu menu = new Menu(MenuHandler_KickReason);
	menu.SetTitle("Кикнуть игрока: причина");
	menu.ExitBackButton = true;

	char path[PLATFORM_MAX_PATH], line[192];
	BuildPath(Path_SM, path, sizeof(path), "configs/kick_reasons.txt");
	File f = OpenFile(path, "r");
	if (f != null)
	{
		while (!f.EndOfFile() && f.ReadLine(line, sizeof(line)))
		{
			TrimString(line);
			if (line[0] == '\0' || (line[0] == '/' && line[1] == '/'))
			{
				continue;
			}
			int sep = FindCharInString(line, '|');
			if (sep > 0)
			{
				line[sep] = '\0';
				menu.AddItem(line, line[sep + 1]);
			}
			else
			{
				menu.AddItem(line, line);
			}
		}
		delete f;
	}
	if (menu.ItemCount == 0)
	{
		menu.AddItem("Лаги", "Лаги");
		menu.AddItem("AFK", "AFK");
		menu.AddItem("Запрещенный спрей", "Запрещенный спрей");
		menu.AddItem("Долгое нахождение в наблюдателях", "Долгое нахождение в наблюдателях");
		menu.AddItem("Кикнут администратором", "Другая причина\n - после кика напишите причину в чате на сайте");
	}

	menu.Display(client, MENU_TIME_FOREVER);
}

#if SOURCEMOD_V_MAJOR == 1 && SOURCEMOD_V_MINOR < 8
// SM 1.7: TopMenuHandler is still an old-style functag
public AdminMenu_Kick(Handle:topmenu, TopMenuAction:action, TopMenuObject:object_id, param, String:buffer[], maxlength)
#else
public void AdminMenu_Kick(TopMenu topmenu,
					  TopMenuAction action,
					  TopMenuObject object_id,
					  int param,
					  char[] buffer,
					  int maxlength)
#endif
{
	if (action == TopMenuAction_DisplayOption)
	{
		Format(buffer, maxlength, "%T", "Kick player", param);
	}
	else if (action == TopMenuAction_SelectOption)
	{
		DisplayKickMenu(param);
	}
}

public int MenuHandler_Kick(Menu menu, MenuAction action, int param1, int param2)
{
	if (action == MenuAction_End)
	{
		delete menu;
	}
	else if (action == MenuAction_Cancel)
	{
		if (param2 == MenuCancel_ExitBack && hTopMenu)
		{
			hTopMenu.Display(param1, TopMenuPosition_LastCategory);
		}
	}
	else if (action == MenuAction_Select)
	{
		char info[32];
		int userid, target;

		menu.GetItem(param2, info, sizeof(info));
		userid = StringToInt(info);

		if ((target = GetClientOfUserId(userid)) == 0)
		{
			PrintToChat(param1, "[SM] %t", "Player no longer available");
			DisplayKickMenu(param1);
		}
		else if (!CanUserTarget(param1, target))
		{
			PrintToChat(param1, "[SM] %t", "Unable to target");
			DisplayKickMenu(param1);
		}
		else
		{
			g_iKickTarget[param1] = userid;
			DisplayKickReasonMenu(param1);
		}
	}

	return 0;
}

public int MenuHandler_KickReason(Menu menu, MenuAction action, int param1, int param2)
{
	if (action == MenuAction_End)
	{
		delete menu;
	}
	else if (action == MenuAction_Cancel)
	{
		if (param2 == MenuCancel_ExitBack)
		{
			DisplayKickMenu(param1);
		}
	}
	else if (action == MenuAction_Select)
	{
		char reason[192];
		menu.GetItem(param2, reason, sizeof(reason));
		int target = GetClientOfUserId(g_iKickTarget[param1]);
		g_iKickTarget[param1] = 0;

		if (target == 0)
		{
			PrintToChat(param1, "[SM] %t", "Player no longer available");
		}
		else if (!CanUserTarget(param1, target))
		{
			PrintToChat(param1, "[SM] %t", "Unable to target");
		}
		else
		{
			char name[MAX_NAME_LENGTH];
			GetClientName(target, name, sizeof(name));
			ShowActivity2(param1, "[SM] ", "%t", "Kicked target reason", "_s", name, reason);
			PerformKick(param1, target, reason);
		}

		/* Re-draw the target menu if the admin is still here */
		if (IsClientInGame(param1) && !IsClientInKickQueue(param1))
		{
			DisplayKickMenu(param1);
		}
	}

	return 0;
}

public Action Command_Kick(int client, int args)
{
	if (args < 1)
	{
		if ((GetCmdReplySource() == SM_REPLY_TO_CHAT) && (client != 0))
		{
			DisplayKickMenu(client);
		}
		else
		{
			ReplyToCommand(client, "[SM] Usage: sm_kick <#userid|name> [reason]");
		}

		return Plugin_Handled;
	}

	char Arguments[256];
	GetCmdArgString(Arguments, sizeof(Arguments));

	char arg[65];
	int len = BreakString(Arguments, arg, sizeof(arg));

	if (len == -1)
	{
		/* Safely null terminate */
		len = 0;
		Arguments[0] = '\0';
	}

	char target_name[MAX_TARGET_LENGTH];
	int target_list[MAXPLAYERS], target_count;
	bool tn_is_ml;

	if ((target_count = ProcessTargetString(
			arg,
			client,
			target_list,
			MAXPLAYERS,
			COMMAND_FILTER_CONNECTED,
			target_name,
			sizeof(target_name),
			tn_is_ml)) > 0)
	{
		char reason[64];
		strcopy(reason, sizeof(reason), Arguments[len]);

		if (tn_is_ml)
		{
			if (reason[0] == '\0')
			{
				ShowActivity2(client, "[SM] ", "%t", "Kicked target", target_name);
			}
			else
			{
				ShowActivity2(client, "[SM] ", "%t", "Kicked target reason", target_name, reason);
			}
		}
		else
		{
			if (reason[0] == '\0')
			{
				ShowActivity2(client, "[SM] ", "%t", "Kicked target", "_s", target_name);
			}
			else
			{
				ShowActivity2(client, "[SM] ", "%t", "Kicked target reason", "_s", target_name, reason);
			}
		}

		int kick_self = 0;

		for (int i = 0; i < target_count; i++)
		{
			/* Kick everyone else first */
			if (target_list[i] == client)
			{
				kick_self = client;
			}
			else
			{
				PerformKick(client, target_list[i], reason);
			}
		}

		if (kick_self)
		{
			PerformKick(client, client, reason);
		}
	}
	else
	{
		ReplyToTargetError(client, target_count);
	}

	return Plugin_Handled;
}
