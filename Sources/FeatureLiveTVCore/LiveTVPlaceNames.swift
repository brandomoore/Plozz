import Foundation

enum LiveTVPlaceNames {
    static let tagPlaces: [String] = {
        var places = Set<String>()
        for source in [table] + countryTables.values {
            for line in source.split(separator: "\n") {
                let parts = line.split(separator: "|")
                if parts.count == 3, parts[2] != "f" { places.insert(String(parts[1])) }
            }
        }
        var seen = Set<String>()
        return places.sorted().filter { seen.insert(LiveTVFilterTagCatalog.regionTagID($0)).inserted }
    }()

    static let table = """
CB|British Columbia|s
NY|New York|s
Ft Worth|Fort Worth|p
Ft Myers|Fort Myers|p
New York|New York|p
Los Angeles|Los Angeles|p
Chicago|Chicago|p
Dallas|Dallas|p
Fort Worth|Fort Worth|p
Philadelphia|Philadelphia|p
Houston|Houston|p
Atlanta|Atlanta|p
Hagerstown|Hagerstown|p
Washington, D.C.|Washington, D.C.|p
San Francisco|San Francisco|p
Oakland|Oakland|p
San Jose|San Jose|p
Manchester|Manchester|p
Boston|Boston|p
Sarasota|Sarasota|p
Tampa|Tampa|p
St. Petersburg|St. Petersburg|p
Prescott|Prescott|p
Phoenix|Phoenix|p
Seattle|Seattle|p
Tacoma|Tacoma|p
Detroit|Detroit|p
Orlando|Orlando|p
Daytona Beach|Daytona Beach|p
Melbourne|Melbourne|p
Minneapolis|Minneapolis|p
St. Paul|St. Paul|p
Denver|Denver|p
Miami|Miami|p
Fort Lauderdale|Fort Lauderdale|p
Canton|Canton|p
Cleveland|Cleveland|p
Akron|Akron|p
Sacramento|Sacramento|p
Stockton|Stockton|p
Modesto|Modesto|p
Charlotte|Charlotte|p
Fayetteville|Fayetteville|p
Raleigh|Raleigh|p
Durham|Durham|p
Portland|Portland|p
St. Louis|St. Louis|p
Nashville|Nashville|p
Indianapolis|Indianapolis|p
Pittsburgh|Pittsburgh|p
Salt Lake City|Salt Lake City|p
Baltimore|Baltimore|p
San Diego|San Diego|p
San Antonio|San Antonio|p
Kansas City|Kansas City|p
Hartford|Hartford|p
New Haven|New Haven|p
Austin|Austin|p
Columbus|Columbus|p
Greenville|Greenville|p
Spartanburg|Spartanburg|p
Asheville|Asheville|p
Anderson|Anderson|p
Cincinnati|Cincinnati|p
Milwaukee|Milwaukee|p
West Palm Beach|West Palm Beach|p
Fort Pierce|Fort Pierce|p
Las Vegas|Las Vegas|p
Jacksonville|Jacksonville|p
Harrisburg|Harrisburg|p
Lancaster|Lancaster|p
Lebanon|Lebanon|p
York|York|p
Grand Rapids|Grand Rapids|p
Kalamazoo|Kalamazoo|p
Battle Creek|Battle Creek|p
Norfolk|Norfolk|p
Portsmouth|Portsmouth|p
Newport News|Newport News|p
Anniston|Anniston|p
Tuscaloosa|Tuscaloosa|p
Birmingham|Birmingham|p
Greensboro|Greensboro|p
High Point|High Point|p
Winston|Winston|p
Salem|Salem|p
Oklahoma City|Oklahoma City|p
Albuquerque|Albuquerque|p
Santa Fe|Santa Fe|p
Louisville|Louisville|p
New Orleans|New Orleans|p
Memphis|Memphis|p
Providence|Providence|p
New Bedford|New Bedford|p
Fort Myers|Fort Myers|p
Naples|Naples|p
Fresno|Fresno|p
Visalia|Visalia|p
Buffalo|Buffalo|p
Richmond|Richmond|p
Petersburg|Petersburg|p
Fort Walton Beach|Fort Walton Beach|p
Mobile|Mobile|p
Pensacola|Pensacola|p
Little Rock|Little Rock|p
Pine Bluff|Pine Bluff|p
Wilkes Barre|Wilkes Barre|p
Scranton|Scranton|p
Hazleton|Hazleton|p
Knoxville|Knoxville|p
Tulsa|Tulsa|p
Albany|Albany|p
Schenectady|Schenectady|p
Troy|Troy|p
Lexington|Lexington|p
Dayton|Dayton|p
Sierra Vista|Sierra Vista|p
Tucson|Tucson|p
Spokane|Spokane|p
Des Moines|Des Moines|p
Ames|Ames|p
Green Bay|Green Bay|p
Appleton|Appleton|p
Honolulu|Honolulu|p
Roanoke|Roanoke|p
Lynchburg|Lynchburg|p
Wichita|Wichita|p
Hutchinson|Hutchinson|p
Flint|Flint|p
Saginaw|Saginaw|p
Bay City|Bay City|p
Omaha|Omaha|p
Springfield|Springfield|p
Florence|Florence|p
Huntsville|Huntsville|p
Decatur|Decatur|p
Columbia|Columbia|p
Madison|Madison|p
Auburn|Auburn|p
Rochester|Rochester|p
Harlingen|Harlingen|p
Weslaco|Weslaco|p
Brownsville|Brownsville|p
McAllen|McAllen|p
Toledo|Toledo|p
Charleston|Charleston|p
Huntington|Huntington|p
Waco|Waco|p
Temple|Temple|p
Bryan|Bryan|p
Savannah|Savannah|p
Chattanooga|Chattanooga|p
Colorado Springs|Colorado Springs|p
Pueblo|Pueblo|p
Syracuse|Syracuse|p
Las Cruces|Las Cruces|p
El Paso|El Paso|p
Paducah|Paducah|p
Cape Girardeau|Cape Girardeau|p
Shreveport|Shreveport|p
Texarkana|Texarkana|p
Champaign|Champaign|p
Urbana|Urbana|p
Burlington|Burlington|p
Plattsburgh|Plattsburgh|p
Cedar Rapids|Cedar Rapids|p
Waterloo|Waterloo|p
Iowa City|Iowa City|p
Dubuque|Dubuque|p
Baton Rouge|Baton Rouge|p
Fort Smith|Fort Smith|p
Springdale|Springdale|p
Rogers|Rogers|p
Myrtle Beach|Myrtle Beach|p
Boise|Boise|p
Jackson|Jackson|p
South Bend|South Bend|p
Elkhart|Elkhart|p
Tri|Tri|p
Cities|Cities|p
New Bern|New Bern|p
Washington|Washington|p
Reno|Reno|p
Davenport|Davenport|p
Rock Island|Rock Island|p
Moline|Moline|p
Tallahassee|Tallahassee|p
Thomasville|Thomasville|p
Lufkin|Lufkin|p
Nacogdoches|Nacogdoches|p
Tyler|Tyler|p
Longview|Longview|p
Lincoln|Lincoln|p
Hastings|Hastings|p
Kearney|Kearney|p
Augusta|Augusta|p
Aiken|Aiken|p
Evansville|Evansville|p
Fort Wayne|Fort Wayne|p
Mitchell|Mitchell|p
Sioux Falls|Sioux Falls|p
Johnstown|Johnstown|p
Altoona|Altoona|p
State College|State College|p
Fargo|Fargo|p
Valley City|Valley City|p
Yakima|Yakima|p
Pasco|Pasco|p
Richland|Richland|p
Kennewick|Kennewick|p
Holyoke|Holyoke|p
Traverse City|Traverse City|p
Cadillac|Cadillac|p
Lansing|Lansing|p
Youngstown|Youngstown|p
Macon|Macon|p
Eugene|Eugene|p
Montgomery|Montgomery|p
Selma|Selma|p
Peoria|Peoria|p
Bloomington|Bloomington|p
Santa Barbara|Santa Barbara|p
Santa Maria|Santa Maria|p
San Luis Obispo|San Luis Obispo|p
Lafayette|Lafayette|p
Bakersfield|Bakersfield|p
Wilmington|Wilmington|p
Monterey|Monterey|p
Salinas|Salinas|p
La Crosse|La Crosse|p
Eau Claire|Eau Claire|p
Corpus Christi|Corpus Christi|p
Salisbury|Salisbury|p
Amarillo|Amarillo|p
Wausau|Wausau|p
Rhinelander|Rhinelander|p
Tupelo|Tupelo|p
West Point|West Point|p
Starkville|Starkville|p
Jefferson City|Jefferson City|p
Chico|Chico|p
Redding|Redding|p
Rockford|Rockford|p
Duluth|Duluth|p
Superior|Superior|p
Medford|Medford|p
Klamath Falls|Klamath Falls|p
Lubbock|Lubbock|p
Topeka|Topeka|p
Monroe|Monroe|p
El Dorado|El Dorado|p
Beaumont|Beaumont|p
Port Arthur|Port Arthur|p
Odessa|Odessa|p
Midland|Midland|p
Palm Springs|Palm Springs|p
Anchorage|Anchorage|p
Williston|Williston|p
Minot|Minot|p
Bismarck|Bismarck|p
Dickinson|Dickinson|p
Panama City|Panama City|p
Sioux City|Sioux City|p
Wichita Falls|Wichita Falls|p
Lawton|Lawton|p
Joplin|Joplin|p
Pittsburg|Pittsburg|p
Mason City|Mason City|p
Erie|Erie|p
Idaho Falls|Idaho Falls|p
Pocatello|Pocatello|p
Bangor|Bangor|p
Gainesville|Gainesville|p
Biloxi|Biloxi|p
Gulfport|Gulfport|p
Terre Haute|Terre Haute|p
Sherman|Sherman|p
Ada|Ada|p
Missoula|Missoula|p
Binghamton|Binghamton|p
Wheeling|Wheeling|p
Steubenville|Steubenville|p
Yuma|Yuma|p
El Centro|El Centro|p
Billings|Billings|p
Abilene|Abilene|p
Sweetwater|Sweetwater|p
Bluefield|Bluefield|p
Beckley|Beckley|p
Oak Hill|Oak Hill|p
Hattiesburg|Hattiesburg|p
Laurel|Laurel|p
Rapid City|Rapid City|p
Dothan|Dothan|p
Utica|Utica|p
Clarksburg|Clarksburg|p
Weston|Weston|p
Harrisonburg|Harrisonburg|p
Quincy|Quincy|p
Hannibal|Hannibal|p
Keokuk|Keokuk|p
Charlottesville|Charlottesville|p
Lake Charles|Lake Charles|p
Corning|Corning|p
Elmira|Elmira|p
Watertown|Watertown|p
Bowling Green|Bowling Green|p
Marquette|Marquette|p
Jonesboro|Jonesboro|p
Alexandria|Alexandria|p
Laredo|Laredo|p
Butte|Butte|p
Bozeman|Bozeman|p
Bend|Bend|p
Grand Junction|Grand Junction|p
Montrose|Montrose|p
Twin Falls|Twin Falls|p
Lima|Lima|p
Great Falls|Great Falls|p
Meridian|Meridian|p
Cheyenne|Cheyenne|p
Scottsbluff|Scottsbluff|p
Parkersburg|Parkersburg|p
Greenwood|Greenwood|p
Eureka|Eureka|p
San Angelo|San Angelo|p
Casper|Casper|p
Riverton|Riverton|p
Mankato|Mankato|p
Ottumwa|Ottumwa|p
Kirksville|Kirksville|p
St. Joseph|St. Joseph|p
Fairbanks|Fairbanks|p
Zanesville|Zanesville|p
Victoria|Victoria|p
Helena|Helena|p
Presque Isle|Presque Isle|p
Juneau|Juneau|p
Alpena|Alpena|p
North Platte|North Platte|p
Glendive|Glendive|p
Montréal|Montréal|p
Québec|Québec|p
Quebec City|Québec|p
Trois-Rivières|Trois-Rivières|p
Trois Rivieres|Trois-Rivières|p
Saguenay|Saguenay|p
Sherbrooke|Sherbrooke|p
Gatineau|Gatineau|p
Hull|Hull|p
Moncton|Moncton|p
Saint John|Saint John|p
St. John's|St. John's|p
Charlottetown|Charlottetown|p
Halifax|Halifax|p
Sydney|Sydney|p
Fredericton|Fredericton|p
Ottawa|Ottawa|p
Toronto|Toronto|p
Kitchener|Kitchener|p
Cambridge|Cambridge|p
Guelph|Guelph|p
London|London|p
Windsor|Windsor|p
Hamilton|Hamilton|p
Barrie|Barrie|p
Sudbury|Sudbury|p
Thunder Bay|Thunder Bay|p
Winnipeg|Winnipeg|p
Regina|Regina|p
Saskatoon|Saskatoon|p
Calgary|Calgary|p
Edmonton|Edmonton|p
Lethbridge|Lethbridge|p
Red Deer|Red Deer|p
Medicine Hat|Medicine Hat|p
Grande Prairie|Grande Prairie|p
Fort McMurray|Fort McMurray|p
Vancouver|Vancouver|p
Kelowna|Kelowna|p
Prince George|Prince George|p
Kamloops|Kamloops|p
Nanaimo|Nanaimo|p
Abbotsford|Abbotsford|p
Chilliwack|Chilliwack|p
Yellowknife|Yellowknife|p
Whitehorse|Whitehorse|p
Iqaluit|Iqaluit|p
Kingston|Kingston|p
Peterborough|Peterborough|p
Oshawa|Oshawa|p
Belleville|Belleville|p
Brantford|Brantford|p
Niagara|Niagara|p
St. Catharines|St. Catharines|p
Timmins|Timmins|p
North Bay|North Bay|p
Sault Ste. Marie|Sault Ste. Marie|p
Rouyn-Noranda|Rouyn-Noranda|p
Rouyn Noranda|Rouyn-Noranda|p
Rimouski|Rimouski|p
Drummondville|Drummondville|p
Granby|Granby|p
Saint-Hyacinthe|Saint-Hyacinthe|p
Brandon|Brandon|p
Prince Albert|Prince Albert|p
Moose Jaw|Moose Jaw|p
Swift Current|Swift Current|p
Brockville|Brockville|p
Cornwall|Cornwall|p
Pembroke|Pembroke|p
Mississauga|Mississauga|p
Brampton|Brampton|p
Markham|Markham|p
Oakville|Oakville|p
Laval|Laval|p
Longueuil|Longueuil|p
Lloydminster|Lloydminster|p
Cranbrook|Cranbrook|p
Dawson Creek|Dawson Creek|p
Terrace|Terrace|p
Kenora|Kenora|p
Wingham|Wingham|p
Orillia|Orillia|p
Stratford|Stratford|p
Chatham|Chatham|p
Sarnia|Sarnia|p
Owen Sound|Owen Sound|p
Cape Breton|Cape Breton|p
Truro|Truro|p
Yarmouth|Yarmouth|p
Corner Brook|Corner Brook|p
Gander|Gander|p
Grand Falls|Grand Falls|p
Bathurst|Bathurst|p
Edmundston|Edmundston|p
Campbellton|Campbellton|p
Val-d'Or|Val-d'Or|p
Val d'Or|Val-d'Or|p
Chicoutimi|Chicoutimi|p
Jonquière|Jonquière|p
Baie-Comeau|Baie-Comeau|p
Baie Comeau|Baie-Comeau|p
Sept-Îles|Sept-Îles|p
Sept Iles|Sept-Îles|p
Gaspé|Gaspé|p
Rivière-du-Loup|Rivière-du-Loup|p
Riviere du Loup|Rivière-du-Loup|p
Victoriaville|Victoriaville|p
Joliette|Joliette|p
Saint-Jérôme|Saint-Jérôme|p
Saint Jerome|Saint-Jérôme|p
Lévis|Lévis|p
Atlantic|Atlantic|p
Atlantique|Atlantic|p
Maritimes|Maritimes|p
Maritime|Maritimes|p
Acadie|Acadie|p
Acadia|Acadie|p
Estrie|Estrie|p
Mauricie|Mauricie|p
Manitoba|Manitoba|s
Ontario|Ontario|s
Pacific|Pacific|f
Prairies|Prairies|p
Prairie|Prairies|p
East|East|f
West|West|f
Alberta|Alberta|s
Saskatchewan|Saskatchewan|s
British Columbia|British Columbia|s
Colombie-Britannique|British Columbia|s
BC|British Columbia|s
Yukon|Yukon|s
Nunavut|Nunavut|s
Northwest Territories|Northwest Territories|s
Newfoundland|Newfoundland|s
Labrador|Labrador|s
Nova Scotia|Nova Scotia|s
New Brunswick|New Brunswick|s
Prince Edward Island|Prince Edward Island|s
PEI|Prince Edward Island|s
Northern Ontario|Northern Ontario|p
Capital Region|Capital Region|p
Est-Québec|Est-Québec|p
Rocky Mountain|Rocky Mountain|p
Northwest|Northwest|p
Midwest|Midwest|p
Southeast|Southeast|p
Southwest|Southwest|p
Northeast|Northeast|p
Mid-Atlantic|Mid-Atlantic|p
South Florida|South Florida|p
Central NY|Central NY|p
So Cal|Southern California|p
SoCal|Southern California|p
Mountain|Mountain|f
Coastal|Coastal|p
Worcester|Worcester|p
Pittsfield|Pittsfield|p
Winston-Salem|Winston-Salem|p
Wilkes-Barre|Wilkes-Barre|p
Orange County|Orange County|p
Brooklyn|Brooklyn|p
Queens|Queens|p
Bronx|Bronx|p
Manhattan|Manhattan|p
Staten Island|Staten Island|p
Long Island|Long Island|p
Saint Paul|Saint Paul|p
College Station|College Station|p
Ocala|Ocala|p
Grand Forks|Grand Forks|p
Atlantic City|Atlantic City|p
Tri-Cities|Tri-Cities|p
Bristol|Bristol|p
Johnson City|Johnson City|p
Kingsport|Kingsport|p
Valdosta|Valdosta|p
Garden City|Garden City|p
Saint Joseph|Saint Joseph|p
Ardmore|Ardmore|p
Denison|Denison|p
Farmington|Farmington|p
Flagstaff|Flagstaff|p
Elko|Elko|p
Provo|Provo|p
Ogden|Ogden|p
Hilo|Hilo|p
Wailuku|Wailuku|p
Guam|Guam|p
Puerto Rico|Puerto Rico|p
San Juan|San Juan|p
Mayaguez|Mayaguez|p
Ponce|Ponce|p
Tijuana|Tijuana|p
Chula Vista|Chula Vista|p
Escondido|Escondido|p
Riverside|Riverside|p
San Bernardino|San Bernardino|p
Long Beach|Long Beach|p
Pasadena|Pasadena|p
Glendale|Glendale|p
Burbank|Burbank|p
Galveston|Galveston|p
Arlington|Arlington|p
Plano|Plano|p
Irving|Irving|p
Garland|Garland|p
Denton|Denton|p
Mesa|Mesa|p
Tempe|Tempe|p
Scottsdale|Scottsdale|p
Chandler|Chandler|p
Henderson|Henderson|p
Paradise|Paradise|p
Gary|Gary|p
Hammond|Hammond|p
Quad Cities|Quad Cities|p
Chillicothe|Chillicothe|p
Ashland|Ashland|p
Marion|Marion|p
Owensboro|Owensboro|p
Hopkinsville|Hopkinsville|p
Murfreesboro|Murfreesboro|p
Cookeville|Cookeville|p
Oxford|Oxford|p
Clarksdale|Clarksdale|p
Natchez|Natchez|p
Vicksburg|Vicksburg|p
Zachary|Zachary|p
Brunswick|Brunswick|p
Waycross|Waycross|p
Lake Placid|Lake Placid|p
Sebring|Sebring|p
Destin|Destin|p
Marianna|Marianna|p
Cocoa|Cocoa|p
Titusville|Titusville|p
Vero Beach|Vero Beach|p
Stuart|Stuart|p
Boca Raton|Boca Raton|p
Boynton Beach|Boynton Beach|p
Delray Beach|Delray Beach|p
Hialeah|Hialeah|p
Coral Gables|Coral Gables|p
Key West|Key West|p
Marathon|Marathon|p
Homestead|Homestead|p
Baytown|Baytown|p
Bay Area|Bay Area|m
Silicon Valley|Silicon Valley|p
New England|New England|p
Tri-State|Tri-State|p
Tri State|Tri State|p
Hudson Valley|Hudson Valley|p
Southern Tier|Southern Tier|p
Finger Lakes|Finger Lakes|p
Central Texas|Central Texas|p
Rio Grande Valley|Rio Grande Valley|p
Permian Basin|Permian Basin|p
Big Country|Big Country|p
Panhandle|Panhandle|p
Delta|Delta|p
Ozarks|Ozarks|p
Piedmont|Piedmont|p
Lowcountry|Lowcountry|p
Treasure Coast|Treasure Coast|p
Space Coast|Space Coast|p
Gulf Coast|Gulf Coast|p
Emerald Coast|Emerald Coast|p
Inland Empire|Inland Empire|p
Central Valley|Central Valley|p
Gold Country|Gold Country|p
Four Corners|Four Corners|p
Black Hills|Black Hills|p
Upper Peninsula|Upper Peninsula|p
West Michigan|West Michigan|p
Southwest Florida|Southwest Florida|p
Chicagoland|Chicagoland|p
Twin Cities|Twin Cities|p
Big Sky|Big Sky|p
Alabama|Alabama|s
Alaska|Alaska|s
Arizona|Arizona|s
Arkansas|Arkansas|s
California|California|s
Colorado|Colorado|s
Connecticut|Connecticut|s
Delaware|Delaware|s
Florida|Florida|s
Georgia|Georgia|s
Hawaii|Hawaii|s
Idaho|Idaho|s
Illinois|Illinois|s
Indiana|Indiana|s
Iowa|Iowa|s
Kansas|Kansas|s
Kentucky|Kentucky|s
Louisiana|Louisiana|s
Maine|Maine|s
Maryland|Maryland|s
Massachusetts|Massachusetts|s
Michigan|Michigan|s
Minnesota|Minnesota|s
Mississippi|Mississippi|s
Missouri|Missouri|s
Montana|Montana|s
Nebraska|Nebraska|s
Nevada|Nevada|s
New Hampshire|New Hampshire|s
New Jersey|New Jersey|s
New Mexico|New Mexico|s
North Carolina|North Carolina|s
North Dakota|North Dakota|s
Ohio|Ohio|s
Oklahoma|Oklahoma|s
Oregon|Oregon|s
Pennsylvania|Pennsylvania|s
Rhode Island|Rhode Island|s
South Carolina|South Carolina|s
South Dakota|South Dakota|s
Tennessee|Tennessee|s
Texas|Texas|s
Utah|Utah|s
Vermont|Vermont|s
Virginia|Virginia|s
West Virginia|West Virginia|s
Wisconsin|Wisconsin|s
Wyoming|Wyoming|s
District of Columbia|District of Columbia|s
Carolinas|Carolinas|s
Mount Cheaha|Mount Cheaha|p
Bessemer|Bessemer|p
Homewood|Homewood|p
Hoover|Hoover|p
Gadsden|Gadsden|p
Dozier|Dozier|p
Ozark|Ozark|p
Gulf Shores|Gulf Shores|p
Tuskegee|Tuskegee|p
Opelika|Opelika|p
Demopolis|Demopolis|p
North Pole|North Pole|p
Holbrook|Holbrook|p
Tolleson|Tolleson|p
Green Valley|Green Valley|p
Eureka Springs|Eureka Springs|p
Mountain View|Mountain View|p
Arkadelphia|Arkadelphia|p
Hot Springs|Hot Springs|p
Camden|Camden|p
Harrison|Harrison|p
Arcata|Arcata|p
Hanford|Hanford|p
Tulare|Tulare|p
Merced|Merced|p
Clovis|Clovis|p
Sanger|Sanger|p
Porterville|Porterville|p
Bishop|Bishop|p
Santa Ana|Santa Ana|p
Rancho Palos Verdes|Rancho Palos Verdes|p
Huntington Beach|Huntington Beach|p
Corona|Corona|p
Avalon|Avalon|p
Anaheim|Anaheim|p
Ventura|Ventura|p
Garden Grove|Garden Grove|p
Inglewood|Inglewood|p
Watsonville|Watsonville|p
Colusa|Colusa|p
Ceres|Ceres|p
Fort Bragg|Fort Bragg|p
Cotati|Cotati|p
Concord|Concord|p
Fremont|Fremont|p
San Mateo|San Mateo|p
Vallejo|Vallejo|p
Palo Alto|Palo Alto|p
Calipatria|Calipatria|p
Sterling|Sterling|p
Broomfield|Broomfield|p
Boulder|Boulder|p
Fort Collins|Fort Collins|p
Longmont|Longmont|p
Greeley|Greeley|p
Castle Rock|Castle Rock|p
Waterbury|Waterbury|p
New London|New London|p
New Britain|New Britain|p
Norwich|Norwich|p
Bridgeport|Bridgeport|p
Dover|Dover|p
Seaford|Seaford|p
Cape Coral|Cape Coral|p
Tice|Tice|p
High Springs|High Springs|p
Orange Park|Orange Park|p
Clermont|Clermont|p
Leesburg|Leesburg|p
Panama City Beach|Panama City Beach|p
Live Oak|Live Oak|p
Clearwater|Clearwater|p
Lakeland|Lakeland|p
Venice|Venice|p
Bradenton|Bradenton|p
Tequesta|Tequesta|p
Palm Beach|Palm Beach|p
Lake Worth|Lake Worth|p
Pelham|Pelham|p
Dawson|Dawson|p
Cordele|Cordele|p
Rome|Rome|p
Toccoa|Toccoa|p
Wrens|Wrens|p
Cochran|Cochran|p
Perry|Perry|p
Beaufort|Beaufort|p
Baxley|Baxley|p
Bainbridge|Bainbridge|p
Chatsworth|Chatsworth|p
Dalton|Dalton|p
Kailua|Kailua|p
Waimānalo|Waimānalo|p
Kāneʻohe|Kāneʻohe|p
Kailua-Kona|Kailua-Kona|p
Nampa|Nampa|p
Caldwell|Caldwell|p
Lewiston|Lewiston|p
Moscow|Moscow|p
Coeur d'Alene|Coeur d'Alene|p
Naperville|Naperville|p
Aurora|Aurora|p
Joliet|Joliet|p
Oswego|Oswego|p
Macomb|Macomb|p
Freeport|Freeport|p
Galesburg|Galesburg|p
Olney|Olney|p
Carbondale|Carbondale|p
Mount Vernon|Mount Vernon|p
East St. Louis|East St. Louis|p
Angola|Angola|p
Kokomo|Kokomo|p
Muncie|Muncie|p
Vincennes|Vincennes|p
Fort Dodge|Fort Dodge|p
Newton|Newton|p
Council Bluffs|Council Bluffs|p
Red Oak|Red Oak|p
Lakin|Lakin|p
Ensign|Ensign|p
Dodge City|Dodge City|p
Colby|Colby|p
Great Bend|Great Bend|p
Hoisington|Hoisington|p
Salina|Salina|p
Derby|Derby|p
Lawrence|Lawrence|p
Morehead|Morehead|p
Owenton|Owenton|p
Danville|Danville|p
Beattyville|Beattyville|p
Elizabethtown|Elizabethtown|p
Murray|Murray|p
Pikeville|Pikeville|p
Somerset|Somerset|p
Hazard|Hazard|p
Harlan|Harlan|p
Madisonville|Madisonville|p
Newport|Newport|p
Covington|Covington|p
New Iberia|New Iberia|p
Minden|Minden|p
West Monroe|West Monroe|p
Slidell|Slidell|p
Orono|Orono|p
Poland Spring|Poland Spring|p
Waterville|Waterville|p
Biddeford|Biddeford|p
Calais|Calais|p
Annapolis|Annapolis|p
Frederick|Frederick|p
Silver Spring|Silver Spring|p
Norwell|Norwell|p
Lowell|Lowell|p
Woburn|Woburn|p
Foxborough|Foxborough|p
Marlborough|Marlborough|p
Ann Arbor|Ann Arbor|p
Mount Clemens|Mount Clemens|p
Bad Axe|Bad Axe|p
Muskegon|Muskegon|p
Onondaga|Onondaga|p
East Lansing|East Lansing|p
Escanaba|Escanaba|p
Calumet|Calumet|p
Ishpeming|Ishpeming|p
Cheboygan|Cheboygan|p
Mount Pleasant|Mount Pleasant|p
Manistee|Manistee|p
Vanderbilt|Vanderbilt|p
Brainerd|Brainerd|p
Chisholm|Chisholm|p
St. Cloud|St. Cloud|p
Thief River Falls|Thief River Falls|p
Crookston|Crookston|p
Worthington|Worthington|p
Bude|Bude|p
Magee|Magee|p
Mississippi State|Mississippi State|p
Booneville|Booneville|p
Senatobia|Senatobia|p
Holly Springs|Holly Springs|p
Sedalia|Sedalia|p
Osage Beach|Osage Beach|p
Poplar Bluff|Poplar Bluff|p
Hardin|Hardin|p
Bassett|Bassett|p
Hayes Center|Hayes Center|p
Merriman|Merriman|p
Sidney|Sidney|p
Alliance|Alliance|p
McCook|McCook|p
Laughlin|Laughlin|p
Derry|Derry|p
Merrimack|Merrimack|p
Keene|Keene|p
Littleton|Littleton|p
Secaucus|Secaucus|p
Newark|Newark|p
Middletown Township|Middletown Township|p
Paterson|Paterson|p
Linden|Linden|p
Montclair|Montclair|p
Wildwood|Wildwood|p
Princeton|Princeton|p
Millville|Millville|p
Trenton|Trenton|p
Vineland|Vineland|p
Portales|Portales|p
Hobbs|Hobbs|p
Jamestown|Jamestown|p
Batavia|Batavia|p
Springville|Springville|p
New Rochelle|New Rochelle|p
Riverhead|Riverhead|p
Smithtown|Smithtown|p
Ithaca|Ithaca|p
Carthage|Carthage|p
Saranac Lake|Saranac Lake|p
Hickory|Hickory|p
Linville|Linville|p
Belmont|Belmont|p
Rock Hill|Rock Hill|p
Kannapolis|Kannapolis|p
Chapel Hill|Chapel Hill|p
Goldsboro|Goldsboro|p
Wilson|Wilson|p
Roanoke Rapids|Roanoke Rapids|p
Rocky Mount|Rocky Mount|p
Lumberton|Lumberton|p
Edenton|Edenton|p
Manteo|Manteo|p
Ellendale|Ellendale|p
Devils Lake|Devils Lake|p
Pembina|Pembina|p
Shaker Heights|Shaker Heights|p
Lorain|Lorain|p
Sandusky|Sandusky|p
Athens|Athens|p
Shawnee|Shawnee|p
Woodward|Woodward|p
Norman|Norman|p
Bartlesville|Bartlesville|p
Muskogee|Muskogee|p
Claremore|Claremore|p
Okmulgee|Okmulgee|p
Eufaula|Eufaula|p
Corvallis|Corvallis|p
Grants Pass|Grants Pass|p
Pendleton|Pendleton|p
Bethlehem|Bethlehem|p
Red Lion|Red Lion|p
Clearfield|Clearfield|p
Willow Grove|Willow Grove|p
Jeannette|Jeannette|p
Greensburg|Greensburg|p
Williamsport|Williamsport|p
Aguadilla|Aguadilla|p
San Sebastián|San Sebastián|p
Yauco|Yauco|p
Aguada|Aguada|p
Arecibo|Arecibo|p
Carolina|Carolina|p
Fajardo|Fajardo|p
Caguas|Caguas|p
Toa Baja|Toa Baja|p
Bayamón|Bayamón|p
Guayama|Guayama|p
Naranjito|Naranjito|p
Humacao|Humacao|p
Sumter|Sumter|p
Conway|Conway|p
Allendale|Allendale|p
Hardeeville|Hardeeville|p
Lowry|Lowry|p
Aberdeen|Aberdeen|p
Reliance|Reliance|p
Martin|Martin|p
Lead|Lead|p
Eagle Butte|Eagle Butte|p
Vermillion|Vermillion|p
Brookings|Brookings|p
Sneedville|Sneedville|p
Greeneville|Greeneville|p
Crossville|Crossville|p
Tazewell|Tazewell|p
Jellico|Jellico|p
Franklin|Franklin|p
Hendersonville|Hendersonville|p
Borger|Borger|p
Llano|Llano|p
Killeen|Killeen|p
Lake Dallas|Lake Dallas|p
Rio Grande City|Rio Grande City|p
Rosenberg|Rosenberg|p
Conroe|Conroe|p
Katy|Katy|p
Alvin|Alvin|p
Snyder|Snyder|p
Big Spring|Big Spring|p
Fredericksburg|Fredericksburg|p
Blanco|Blanco|p
Uvalde|Uvalde|p
Kerrville|Kerrville|p
Belton|Belton|p
Montpelier|Montpelier|p
St. Johnsbury|St. Johnsbury|p
Rutland, Vermont|Rutland, Vermont|p
Culpeper|Culpeper|p
Staunton|Staunton|p
Hampton|Hampton|p
Virginia Beach|Virginia Beach|p
Spotsylvania Courthouse|Spotsylvania Courthouse|p
Grundy|Grundy|p
Front Royal|Front Royal|p
Manassas|Manassas|p
Everett|Everett|p
Bellevue|Bellevue|p
Pullman|Pullman|p
Bellingham|Bellingham|p
Grandview|Grandview|p
Lewisburg|Lewisburg|p
Morgantown|Morgantown|p
Martinsburg|Martinsburg|p
Menomonie|Menomonie|p
Chippewa Falls|Chippewa Falls|p
Suring|Suring|p
Shawano|Shawano|p
Janesville|Janesville|p
Racine|Racine|p
Mayville|Mayville|p
Kenosha|Kenosha|p
Fond du Lac|Fond Du Lac|p
Crandon|Crandon|p
Eagle River|Eagle River|p
Park Falls|Park Falls|p
Antigo|Antigo|p
Laramie|Laramie|p
Rock Springs|Rock Springs|p
Hampton Roads|Hampton Roads|p
Tampa Bay|Tampa Bay|p
Ft Lauderdale|Fort Lauderdale|p
Molin|Moline|p
Mt Vernon|Mount Vernon|p
Mt Verno|Mount Vernon|p
Palm Desert|Palm Desert|p
Winter Park|Winter Park|p
Bala Cynwyd|Bala Cynwyd|p
Lompoc|Lompoc|p
Eddy|Eddy|p
Marana|Marana|p
The Colony|The Colony|p
North Las Vegas|North Las Vegas|p
Parker|Parker|p
Mission|Mission|p
Pearland|Pearland|p
Norwalk|Norwalk|p
Pinellas Park|Pinellas Park|p
Incline|Incline|p
Greenwood-Greenville|Greenwood-Greenville|p
Marietta|Marietta|p
Trinidad|Trinidad|p
"""

    static let frenchTable = """
Paris|Paris Île-de-France|p
Paris IDF|Paris Île-de-France|p
Paris Ile-de-France|Paris Île-de-France|p
Ile-de-France|Paris Île-de-France|s
Alpes|Alpes|s
Alpes du Sud|Alpes du Sud|s
DICI Alpes du Sud|Alpes du Sud|s
Alsace|Alsace|s
Aquitaine|Aquitaine|s
Nouvelle Aquitaine|Nouvelle-Aquitaine|s
Nouvelle-Aquitaine|Nouvelle-Aquitaine|s
Auvergne|Auvergne|s
Auvergne Rhone Alpes|Auvergne-Rhône-Alpes|s
Basse Normandie|Basse-Normandie|s
Basse-Normandie|Basse-Normandie|s
BNormandie|Basse-Normandie|s
Haute Normandie|Haute-Normandie|s
Haute-Normandie|Haute-Normandie|s
HNormandie|Haute-Normandie|s
Normandie|Normandie|s
Normandie Caen|Normandie|s
Normandie Rouen|Normandie|s
Bourgogne|Bourgogne|s
Bretagne|Bretagne|s
Centre|Centre-Val de Loire|s
Centre Val de Loire|Centre-Val de Loire|s
Centre-Val de Loire|Centre-Val de Loire|s
Champagne Ardenne|Champagne-Ardenne|s
Champagne-Ardenne|Champagne-Ardenne|s
Champ Ardenne|Champagne-Ardenne|s
Corse|Corse|s
Corse ViaStella|Corse|s
CorseViaStella|Corse|s
Cote d Azur|Côte d'Azur|s
Cote d-Azur|Côte d'Azur|s
Cote dAzur|Côte d'Azur|s
Nice Cote d Azur|Côte d'Azur|s
Nice Cote dAzur|Côte d'Azur|s
Franche Comte|Franche-Comté|s
Franche-Comte|Franche-Comté|s
Haute Provence|Haute-Provence|s
Haute-Provence|Haute-Provence|s
DICI Haute-Provence|Haute-Provence|s
DICI Haute Provence|Haute-Provence|s
Languedoc Roussillon|Languedoc-Roussillon|s
Languedoc-Roussillon|Languedoc-Roussillon|s
LanguedocRou|Languedoc-Roussillon|s
Limousin|Limousin|s
Lorraine|Lorraine|s
Midi Pyrenees|Midi-Pyrénées|s
Midi-Pyrenees|Midi-Pyrénées|s
Nord Pas de Calais|Nord-Pas-de-Calais|s
Nord-Pas-de-Calais|Nord-Pas-de-Calais|s
Nord PDC|Nord-Pas-de-Calais|s
Pays de la Loire|Pays de la Loire|s
Picardie|Picardie|s
Poitou Charentes|Poitou-Charentes|s
Poitou-Charentes|Poitou-Charentes|s
PoitouChar|Poitou-Charentes|s
Provence Alpes|Provence-Alpes|s
Provence-Alpes|Provence-Alpes|s
Prov Alpes|Provence-Alpes|s
Rhone Alpes|Rhône-Alpes|s
Rhone-Alpes|Rhône-Alpes|s
Lyon|Lyon|p
Marseille|Marseille|p
Marseille Provence|Marseille|p
Lille|Lille|p
Grand Lille|Lille|p
Grand Littoral|Littoral|p
Littoral|Littoral|p
Nice|Nice|p
Toulon|Var|p
Toulon Var|Var|p
Var|Var|p
Bordeaux|Bordeaux|p
Toulouse|Toulouse|p
Nantes|Nantes|p
Strasbourg|Strasbourg|p
Rennes|Rennes|p
Montpellier|Montpellier|p
Grenoble|Grenoble|p
Occitanie|Occitanie|s
Guadeloupe|Guadeloupe|s
Guadloupe|Guadeloupe|s
Martinique|Martinique|s
Guyane|Guyane|s
Reunion|La Réunion|s
La Reunion|La Réunion|s
Mayotte|Mayotte|s
Polynesie|Polynésie|s
Tahiti|Polynésie|s
Nouvelle Caledonie|Nouvelle-Calédonie|s
Nouvelle-Caledonie|Nouvelle-Calédonie|s
Kourou|Guyane|p
"""

    static let countryTables: [String: String] = [
        "FR": frenchTable,
        "GB": ukTable,
        "DE": germanyTable,
        "AT": austriaTable,
        "ES": spainTable,
        "NL": netherlandsTable,
        "MX": mexicoTable,
        "BR": brazilTable,
        "AU": australiaTable,
        "PL": polandTable
    ]

    static let ukTable = """
London|London|p
Scotland|Scotland|s
Scot|Scotland|s
STV North|Scotland|s
Wales|Wales|s
Northern Ireland|Northern Ireland|s
NI|Northern Ireland|s
England|England|s
Channel Islands|Channel Islands|s
Channel Island|Channel Islands|s
East Midlands|East Midlands|s
West Midlands|West Midlands|s
Midlands|Midlands|s
North East & Cumbria|North East & Cumbria|s
North East & Cam|North East & Cumbria|s
North East& Cam|North East & Cumbria|s
North West|North West|s
South East|South East|s
South West|South West|s
South & East|South & East|s
East Yorkshire & Lincolnshire|East Yorkshire & Lincolnshire|s
YK LI|East Yorkshire & Lincolnshire|s
Yorkshire|Yorkshire|s
Yorks|Yorkshire|s
Cambridge|Cambridge|p
Oxford|Oxford|p
East|East of England|s
East W|East of England|s
West|West of England|s
South|South of England|s
North|Northern England|s
Anglia|Anglia|s
Anglia East|Anglia|s
Anglia West|Anglia|s
Anglia TV West|Anglia|s
Border|Border|s
Border Scotland|Border|s
Central|Midlands|s
Central East|East Midlands|s
Central West|West Midlands|s
Granada|Granada|s
Meridian|Meridian|s
Tyne Tees|Tyne Tees|s
West Country|West Country|s
Westcountry|West Country|s
Westcountry South West|West Country|s
Westcountry West|West Country|s
"""

    static let germanyTable = """
Baden-Wurttemberg|Baden-Württemberg|s
Baden Wurttemberg|Baden-Württemberg|s
BW|Baden-Württemberg|s
Bayern|Bayern|s
BR Fernsehen Nord|Bayern|s
BR Fernsehen Sud|Bayern|s
BR Fernsehen HD Nord|Bayern|s
BR Fernsehen HD Sud|Bayern|s
BR Nord|Bayern|s
BR Sud|Bayern|s
Berlin|Berlin|s
Brandenburg|Brandenburg|s
Bremen|Bremen|s
Hamburg|Hamburg|s
HH|Hamburg|s
Hessen|Hessen|s
Hessischer Rundfunk|Hessen|s
HR|Hessen|s
Mecklenburg-Vorpommern|Mecklenburg-Vorpommern|s
Mecklenburg Vorpommern|Mecklenburg-Vorpommern|s
Mecklenburg V|Mecklenburg-Vorpommern|s
MV|Mecklenburg-Vorpommern|s
Niedersachsen|Niedersachsen|s
NDS|Niedersachsen|s
Nordrhein-Westfalen|Nordrhein-Westfalen|s
NRW|Nordrhein-Westfalen|s
Rheinland-Pfalz|Rheinland-Pfalz|s
Rheinland Pfalz|Rheinland-Pfalz|s
RP|Rheinland-Pfalz|s
Saarland|Saarland|s
SR|Saarland|s
Sachsen|Sachsen|s
Sachsen-Anhalt|Sachsen-Anhalt|s
Sachsen Anhalt|Sachsen-Anhalt|s
S-Anhalt|Sachsen-Anhalt|s
Schleswig-Holstein|Schleswig-Holstein|s
Schleswig Holstein|Schleswig-Holstein|s
SH|Schleswig-Holstein|s
Thuringen|Thüringen|s
Aachen|Aachen|p
Bielefeld|Bielefeld|p
Bonn|Bonn|p
Dortmund|Dortmund|p
Duisburg|Duisburg|p
Dusseldorf|Düsseldorf|p
Essen|Essen|p
Koln|Köln|p
Koeln|Köln|p
Munster|Münster|p
Siegen|Siegen|p
Wuppertal|Wuppertal|p
Munchen|München|p
Augsburg|Augsburg|p
Augsburgtv|Augsburg|p
Allgau|Allgäu|p
Allgautv|Allgäu|p
Ingolstadt|Ingolstadt|p
TVIngolstadt|Ingolstadt|p
Franken|Franken|s
Mainfranken|Mainfranken|s
Oberfranken|Oberfranken|s
Oberbayern|Oberbayern|s
Ostbayern|Ostbayern|s
Oberpfalz|Oberpfalz|s
Schwaben|Schwaben|s
Niederbayern|Niederbayern|s
Deggendorf|Deggendorf|p
Straubing|Straubing|p
Landshut|Landshut|p
Passau|Passau|p
"""

    static let austriaTable = """
Burgenland|Burgenland|s
ORF2B|Burgenland|s
Karnten|Kärnten|s
ORF2K|Kärnten|s
Niederosterreich|Niederösterreich|s
NO|Niederösterreich|s
ORF2N|Niederösterreich|s
Oberosterreich|Oberösterreich|s
OO|Oberösterreich|s
ORF2O|Oberösterreich|s
Salzburg|Salzburg|s
ORF2S|Salzburg|s
Steiermark|Steiermark|s
ORF2St|Steiermark|s
Tirol|Tirol|s
Tiroler Heimat|Tirol|s
ORF2T|Tirol|s
Vorarlberg|Vorarlberg|s
Landle|Vorarlberg|s
ORF2V|Vorarlberg|s
Wien|Wien|s
ORF2W|Wien|s
"""

    static let spainTable = """
Andalucia|Andalucía|s
AndaluciaTV|Andalucía|s
Canal Sur|Andalucía|s
CanalSur|Andalucía|s
CanalSur2|Andalucía|s
Canal Sur A|Andalucía|s
Aragon|Aragón|s
AragonTV|Aragón|s
Asturias|Asturias|s
TPA|Asturias|s
Islas Baleares|Islas Baleares|s
Baleares|Islas Baleares|s
IB3|Islas Baleares|s
IB 3|Islas Baleares|s
Canarias|Canarias|s
Canaria|Canarias|s
TVCanaria|Canarias|s
Cantabria|Cantabria|s
Castilla-La Mancha|Castilla-La Mancha|s
Castilla La Mancha|Castilla-La Mancha|s
CMM|Castilla-La Mancha|s
CMMTV|Castilla-La Mancha|s
Castilla y Leon|Castilla y León|s
CyL7|Castilla y León|s
CyL8|Castilla y León|s
Cataluna|Cataluña|s
Catalunya|Cataluña|s
TV3|Cataluña|s
TV3 Cat|Cataluña|s
TV3 Cast|Cataluña|s
TeveCat|Cataluña|s
Extremadura|Extremadura|s
CanalExtremadura|Extremadura|s
Galicia|Galicia|s
TVG|Galicia|s
TVGA2|Galicia|s
Madrid|Madrid|s
TeleMadrid|Madrid|s
Tele Madrid|Madrid|s
La Otra|Madrid|s
LaOtra|Madrid|s
Murcia|Murcia|s
Region Murcia|Murcia|s
Region de Murcia|Murcia|s
7RM|Murcia|s
TVMurciana|Murcia|s
Navarra|Navarra|s
Pais Vasco|País Vasco|s
Euskadi|País Vasco|s
Basque|País Vasco|s
ETB|País Vasco|s
ETB1|País Vasco|s
ETB2|País Vasco|s
ETB3|País Vasco|s
ETB4|País Vasco|s
La Rioja|La Rioja|s
Comunidad Valenciana|Comunidad Valenciana|s
Valencia|Comunidad Valenciana|s
A Punt|Comunidad Valenciana|s
APunt|Comunidad Valenciana|s
Melilla|Melilla|p
Ceuta|Ceuta|p
Cordoba|Córdoba|p
Granada|Granada|p
Malaga|Málaga|p
Sevilla|Sevilla|p
Barcelona|Barcelona|p
Beteve|Barcelona|p
Huelva|Huelva|p
HuelvaTV|Huelva|p
Algeciras|Algeciras|p
Estepona|Estepona|p
Lebrija|Lebrija|p
LebrijaTV|Lebrija|p
"""

    static let netherlandsTable = """
Drenthe|Drenthe|s
Flevoland|Flevoland|s
Friesland|Friesland|s
Fryslan|Friesland|s
Gelderland|Gelderland|s
Groningen|Groningen|s
Noord|Groningen|s
Limburg|Limburg|s
L1|Limburg|s
Noord-Brabant|Noord-Brabant|s
Noord Brabant|Noord-Brabant|s
Brabant|Noord-Brabant|s
Noord-Holland|Noord-Holland|s
Noord Holland|Noord-Holland|s
NH|Noord-Holland|s
Overijssel|Overijssel|s
Oost|Overijssel|s
Utrecht|Utrecht|s
UStad|Utrecht|p
Zeeland|Zeeland|s
Zuid-Holland|Zuid-Holland|s
Zuid Holland|Zuid-Holland|s
West|Zuid-Holland|s
Rijnmond|Rijnmond|p
Amsterdam|Amsterdam|p
AT5|Amsterdam|p
Den Haag|Den Haag|p
Den Haag Totaal|Den Haag|p
Haaglanden|Den Haag|p
Eindhoven|Eindhoven|p
Studio040|Eindhoven|p
"""

    static let mexicoTable = """
Acapulco|Acapulco|p
Aguascalientes|Aguascalientes|p
Altamira|Altamira|p
Camargo|Camargo|p
Campeche|Campeche|p
Cancun|Cancún|p
Celaya|Celaya|p
Chetumal|Chetumal|p
Chihuahua|Chihuahua|p
Chilpancingo|Chilpancingo|p
Chimalhuacan|Chimalhuacán|p
Ciudad Juarez|Ciudad Juárez|p
Juarez|Ciudad Juárez|p
Ciudad de Mexico|Ciudad de México|p
CDMX|Ciudad de México|p
Metro|Ciudad de México|m
Ciudad Victoria|Ciudad Victoria|p
Victoria|Ciudad Victoria|p
Coatzacoalcos|Coatzacoalcos|p
Cordoba|Córdoba|p
Cuernavaca|Cuernavaca|p
Delicias|Delicias|p
Ecatepec|Ecatepec|p
Ensenada|Ensenada|p
Guadalajara|Guadalajara|p
GDL|Guadalajara|p
Irapuato|Irapuato|p
Ixtapaluca|Ixtapaluca|p
Manzanillo|Manzanillo|p
Matamoros|Matamoros|p
Melchor Ocampo|Melchor Ocampo|p
Merida|Mérida|p
Mexicali|Mexicali|p
Monterrey|Monterrey|p
MTY|Monterrey|p
Nogales|Nogales|p
Nuevo Laredo|Nuevo Laredo|p
Oaxaca|Oaxaca|p
Orizaba|Orizaba|p
Pachuca|Pachuca|p
Parral|Parral|p
Piedras Negras|Piedras Negras|p
Poza Rica|Poza Rica|p
Puerto Vallarta|Puerto Vallarta|p
Queretaro|Querétaro|p
Reynosa|Reynosa|p
Saltillo|Saltillo|p
San Juan del Rio|San Juan del Río|p
San Luis Potosi|San Luis Potosí|p
Tampico|Tampico|p
Tehuacan|Tehuacán|p
Tijuana|Tijuana|p
Tlaxcala|Tlaxcala|p
Tulancingo|Tulancingo|p
Villahermosa|Villahermosa|p
Zacatecas|Zacatecas|p
Zapopan|Zapopan|p
"""

    static let brazilTable = """
Amazonas|Amazonas|s
AM|Amazonas|s
Bahia|Bahia|s
BA|Bahia|s
Goias|Goiás|s
GO|Goiás|s
Maranhao|Maranhão|s
MA|Maranhão|s
Minas Gerais|Minas Gerais|s
Minas|Minas Gerais|s
MG|Minas Gerais|s
Para|Pará|s
PA|Pará|s
Parana|Paraná|s
PR|Paraná|s
Piaui|Piauí|s
PI|Piauí|s
Rio de Janeiro|Rio de Janeiro|s
RJ|Rio de Janeiro|s
Rio Grande do Sul|Rio Grande do Sul|s
RS|Rio Grande do Sul|s
Sao Paulo|São Paulo|s
SP|São Paulo|s
Brasilia|Brasília|p
DF|Brasília|p
Goiania|Goiânia|p
Belo Horizonte|Belo Horizonte|p
Belem|Belém|p
Porto Alegre|Porto Alegre|p
Porto Algre|Porto Alegre|p
Campinas|Campinas|p
Bauru|Bauru|p
Sorocaba|Sorocaba|p
Sao Jose do Rio Preto|São José do Rio Preto|p
Santos|Santos|p
Sao Jose dos Campos|São José dos Campos|p
SJ dos Campos|São José dos Campos|p
Cuiaba|Cuiabá|p
Fortaleza|Fortaleza|p
Manaus|Manaus|p
Natal|Natal|p
Vitoria|Vitória|p
Nordeste|Nordeste|s
"""

    static let australiaTable = """
New South Wales|New South Wales|s
NSW|New South Wales|s
Queensland|Queensland|s
QLD|Queensland|s
South Australia|South Australia|s
SA|South Australia|s
Victoria|Victoria|s
VIC|Victoria|s
Western Australia|Western Australia|s
WA|Western Australia|s
Tasmania|Tasmania|s
TAS|Tasmania|s
Northern Territory|Northern Territory|s
NT|Northern Territory|s
Australian Capital Territory|Australian Capital Territory|s
ACT|Australian Capital Territory|s
Sydney|Sydney|p
Melbourne|Melbourne|p
Brisbane|Brisbane|p
Perth|Perth|p
Adelaide|Adelaide|p
Canberra|Canberra|p
Hobart|Hobart|p
Darwin|Darwin|p
Gold Coast|Gold Coast|p
Gold-Coast|Gold Coast|p
Newcastle|Newcastle|p
Lismore|Lismore|p
"""

    static let polandTable = """
Bialystok|Białystok|p
Bydgoszcz|Bydgoszcz|p
Gdansk|Gdańsk|p
Gorzow Wielkopolski|Gorzów Wielkopolski|p
Gorzow|Gorzów Wielkopolski|p
Katowice|Katowice|p
Kielce|Kielce|p
Krakow|Kraków|p
Lodz|Łódź|p
Lublin|Lublin|p
Olsztyn|Olsztyn|p
Opole|Opole|p
Poznan|Poznań|p
Rzeszow|Rzeszów|p
Szczecin|Szczecin|p
Warszawa|Warszawa|p
Wroclaw|Wrocław|p
"""
}
